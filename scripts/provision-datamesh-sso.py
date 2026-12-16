#!/usr/bin/env python3
"""Provision application SSO without rotating existing credentials."""
import argparse, base64, getpass, json, os, secrets, ssl, subprocess, sys
import urllib.request, urllib.parse, urllib.error


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('recovery', help='OpenBao recovery JSON')
    p.add_argument('--ca-file')
    p.add_argument('--namespace', default='datamesh')
    p.add_argument('--sso-url')
    a = p.parse_args()
    def oc(*args):
        return json.loads(subprocess.check_output(['oc', *args]))
    domain = oc('get','ingresses.config.openshift.io','cluster','-o','json')['spec']['domain']
    base = (a.sso_url or 'https://sso.' + domain).rstrip('/')
    u = urllib.parse.urlsplit(base)
    if u.scheme != 'https' or not u.hostname or u.username or u.path or u.query or u.fragment:
        raise RuntimeError('SSO URL must be an HTTPS origin')
    ctx = ssl.create_default_context(cafile=a.ca_file)
    token = os.environ.get('KC_TOKEN') or getpass.getpass('Keycloak master admin access token: ')
    with open(a.recovery) as f:
        root_token = json.load(f)['root_token']
    root = base + '/admin/realms/data-product-hub'
    def req(method, path, data=None):
        r = urllib.request.Request(root+path, method=method, data=None if data is None else json.dumps(data).encode(), headers={'Authorization':'Bearer '+token,'Content-Type':'application/json'})
        try:
            with urllib.request.urlopen(r, context=ctx, timeout=30) as f:
                b=f.read(); return json.loads(b) if b else None
        except urllib.error.HTTPError as e:
            raise RuntimeError(f'Keycloak {method} {path}: HTTP {e.code}') from None
    def bao(command, path, payload=None, cas=None):
        # Fixed shell program; credentials travel over stdin only.
        args = ['oc','-n','openbao','exec','-i','openbao-0','--','sh','-ec',
                'IFS= read -r BAO_TOKEN; export BAO_TOKEN BAO_ADDR=http://127.0.0.1:8200; exec bao "$@"','bao','kv',command]
        if command == 'get': args += ['-format=json']
        else: args += ['-cas='+str(cas)]
        args += ['secret/datamesh/'+path]
        if payload is not None: args += ['-']
        r = subprocess.run(args,input=root_token+'\n'+(json.dumps(payload) if payload is not None else ''),text=True,capture_output=True)
        if r.returncode:
            if command=='get':
                # The CLI can emit its missing-value message on either stream.
                diagnostic = r.stdout + '\n' + r.stderr
                if 'No value found at' in diagnostic:
                    return {},0
                if 'Code: 403' in diagnostic or 'permission denied' in diagnostic.lower():
                    raise RuntimeError(f'OpenBao access denied for {path}; verify recovery token and cluster')
                if 'sealed' in diagnostic.lower():
                    raise RuntimeError('OpenBao appears sealed; check bao status')
            raise RuntimeError(f'OpenBao {command} {path} failed (exit {r.returncode}); check access or CAS conflict')
        if command=='get':
            d=json.loads(r.stdout)['data']; return d['data'],d['metadata']['version']
    def store(path, values, old, version):
        merged=dict(old)
        for k,v in values.items():
            if k in old and (not isinstance(old[k],str) or not old[k] or (k=='client_secret' and old[k]!=v)):
                raise RuntimeError(f'Existing {path}/{k} invalid or mismatched; refusing overwrite')
            merged.setdefault(k,v)
        if merged!=old: bao('put',path,merged,version)
    def mapper(path, spec):
        found=[m for m in req('GET',path) if m['name']==spec['name']]
        if not found: req('POST',path,spec)
        elif len(found)!=1 or found[0]['protocolMapper']!=spec['protocolMapper'] or any(found[0]['config'].get(k)!=v for k,v in spec['config'].items()):
            raise RuntimeError('Existing mapper differs: '+spec['name'])
    def audience(name, target, id_token):
        return dict(name=name,protocol='openid-connect',protocolMapper='oidc-audience-mapper',config={'included.client.audience':target,'access.token.claim':'true','id.token.claim':id_token})
    apps=[('airflow','airflow-webserver','/oauth-authorized/keycloak','airflow-oauth'),('superset','superset','/oauth-authorized/keycloak','superset-oauth'),('jupyterhub','jupyterhub','/hub/oauth_callback','jupyterhub'),('mlflow','mlflow','/oauth2/callback','mlflow-oauth'),('marquez','marquez-web','/oauth2/callback','marquez-oauth')]
    # Discover actual admitted route hosts before changing anything.
    routes=[]
    for client,route,callback,path in apps:
        r=oc('-n',a.namespace,'get','route',route,'-o','json')
        host=r['spec']['host']
        if not r['spec'].get('tls') or not any(i.get('host')==host and any(c.get('type')=='Admitted' and c.get('status')=='True' for c in i.get('conditions',[])) for i in r.get('status',{}).get('ingress',[])):
            raise RuntimeError('Route not admitted with TLS: '+route)
        routes.append((client,'https://'+host+callback,path))
    req('GET','')
    for client,redirect,path in routes:
        old,version=bao('get',path)
        matches=[c for c in req('GET','/clients?'+urllib.parse.urlencode({'clientId':client})) if c['clientId']==client]
        pkce=client in ('mlflow','marquez')
        if not matches:
            secret=old.get('client_secret') or secrets.token_urlsafe(48)
            spec=dict(clientId=client,enabled=True,protocol='openid-connect',publicClient=False,standardFlowEnabled=True,directAccessGrantsEnabled=False,serviceAccountsEnabled=False,implicitFlowEnabled=False,redirectUris=[redirect],secret=secret)
            if pkce: spec['attributes']={'pkce.code.challenge.method':'S256'}
            req('POST','/clients',spec)
            matches=[c for c in req('GET','/clients?'+urllib.parse.urlencode({'clientId':client})) if c['clientId']==client]
        if len(matches)!=1: raise RuntimeError('Ambiguous client '+client)
        cp='/clients/'+matches[0]['id']; c=req('GET',cp)
        if not c.get('enabled') or c.get('protocol')!='openid-connect' or c.get('publicClient') or c.get('bearerOnly') or not c.get('standardFlowEnabled') or any(c.get(k) for k in ('directAccessGrantsEnabled','serviceAccountsEnabled','implicitFlowEnabled')):
            raise RuntimeError('Unsafe existing client configuration: '+client)
        if c.get('redirectUris')!=[redirect]: raise RuntimeError('Existing redirect differs for '+client+'; review manually: '+redirect)
        if pkce and c.get('attributes',{}).get('pkce.code.challenge.method')!='S256': raise RuntimeError('Existing PKCE configuration differs: '+client)
        secret=req('GET',cp+'/client-secret')['value']
        if not secret or ('client_secret' in old and old['client_secret']!=secret): raise RuntimeError('Credential mismatch: '+client)
        mp=cp+'/protocol-mappers/models'
        mapper(mp,dict(name='groups',protocol='openid-connect',protocolMapper='oidc-group-membership-mapper',config={'full.path':'true','id.token.claim':'true','access.token.claim':'true','userinfo.token.claim':'true','claim.name':'groups'}))
        if pkce: mapper(mp,audience(client+'-audience',client,'true'))
        if client=='jupyterhub': mapper(mp,audience('datamesh-trino-audience','trino','false'))
        values={'client_secret':secret}
        if pkce: values['cookie_secret']=base64.urlsafe_b64encode(secrets.token_bytes(32)).decode()
        if client=='jupyterhub': values.update(cookie_secret=secrets.token_hex(32),proxy_token=secrets.token_hex(32))
        store(path,values,old,version)
        if client=='jupyterhub':
            old,version=bao('get','jupyterhub-auth-state'); store('jupyterhub-auth-state',{'crypt_key':secrets.token_hex(32)},old,version)
        print(client+': client and OpenBao credentials ready',flush=True)
    names=['datamesh-airflow-oauth','datamesh-superset-oauth','datamesh-jupyterhub','datamesh-mlflow-oauth','datamesh-marquez-oauth']
    import time
    stamp=str(time.time_ns())
    for name in names:
        subprocess.run(['oc','-n',a.namespace,'annotate','externalsecret',name,'force-sync='+stamp,'--overwrite'],check=True)
    for name in names:
        subprocess.run(['oc','-n',a.namespace,'wait','--for=condition=Ready','externalsecret/'+name,'--timeout=180s'],check=True)
        es=oc('-n',a.namespace,'get','externalsecret',name,'-o','json')
        target=es['spec'].get('target',{}).get('name',name)
        actual=oc('-n',a.namespace,'get','secret',target,'-o','json')['data']
        for item in es['spec']['data']:
            ref=item['remoteRef']; source,_=bao('get',ref['key'].removeprefix('datamesh/'))
            if base64.b64decode(actual[item['secretKey']]).decode()!=source[ref['property']]:
                raise RuntimeError('Secret not yet reconciled: '+name+'; rerun after ESO refresh')
    print('All five application secrets verified against OpenBao. Browser login tests remain.')

if __name__=='__main__':
    try: main()
    except (RuntimeError, KeyError, ValueError, OSError, subprocess.CalledProcessError) as e:
        # Do not dump subprocess output or credential-bearing responses.
        print('Provisioning stopped: '+(str(e) if isinstance(e,RuntimeError) else type(e).__name__),file=sys.stderr)
        sys.exit(1)
