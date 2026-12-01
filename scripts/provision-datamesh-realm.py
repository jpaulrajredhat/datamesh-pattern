#!/usr/bin/env python3
import argparse, base64, getpass, json, ssl, subprocess, urllib.request, urllib.error, urllib.parse
p=argparse.ArgumentParser()
p.add_argument('--sso-url', required=True)
p.add_argument('--trino-url', required=True)
p.add_argument('--ca-file')
a=p.parse_args()
for url in (a.sso_url,a.trino_url):
    u=urllib.parse.urlsplit(url)
    if u.scheme!='https' or not u.hostname or u.path not in ('','/') or u.query or u.fragment or u.username: p.error('HTTPS origin required')
base=a.sso_url.rstrip('/')
ctx=ssl.create_default_context(cafile=a.ca_file)
realm='data-product-hub'
secret=json.loads(subprocess.check_output(['oc','-n','keycloak','get','secret','datamesh-client-credentials','-o','json']))
client_secret=base64.b64decode(secret['data']['client-secret']).decode()
token=getpass.getpass('Keycloak admin access token (master realm): ')
def req(method,path,data=None,missing=False):
    body=None if data is None else json.dumps(data).encode()
    r=urllib.request.Request(base+path,data=body,method=method,headers={'Authorization':'Bearer '+token,'Content-Type':'application/json'})
    try:
        with urllib.request.urlopen(r,context=ctx,timeout=30) as f:
            b=f.read(); return json.loads(b) if b else None
    except urllib.error.HTTPError as e:
        if missing and e.code==404: return None
        raise RuntimeError(f'{method} {path}: HTTP {e.code}') from None
root='/admin/realms/'+realm
if req('GET',root,missing=True) is not None:
    raise SystemExit('Realm already exists; refusing to overwrite. Review existing realm manually.')
mapper={'name':'groups','protocol':'openid-connect','protocolMapper':'oidc-group-membership-mapper','consentRequired':False,'config':{'full.path':'true','id.token.claim':'true','access.token.claim':'true','userinfo.token.claim':'true','claim.name':'groups'}}
trino={'clientId':'trino','enabled':True,'protocol':'openid-connect','publicClient':False,'secret':client_secret,'standardFlowEnabled':True,'directAccessGrantsEnabled':False,'serviceAccountsEnabled':False,'redirectUris':[a.trino_url.rstrip('/')+'/oauth2/callback'],'protocolMappers':[mapper]}
# UI/API clients disabled until their exact callback and audience configuration is known.
clients=[trino,{'clientId':'dataproduct-web','enabled':False,'publicClient':True,'protocol':'openid-connect','standardFlowEnabled':True,'directAccessGrantsEnabled':False,'attributes':{'pkce.code.challenge.method':'S256'},'protocolMappers':[mapper]},{'clientId':'dataproduct-api','enabled':False,'bearerOnly':True,'protocol':'openid-connect'}]
req('POST','/admin/realms',{'realm':realm,'enabled':True,'sslRequired':'all','registrationAllowed':False,'clients':clients,'groups':[{'name':'datamesh-admin'},{'name':'mortgage'},{'name':'fraud','subGroups':[{'name':r} for r in ('US','EU','APAC')]}]})
print('Created dedicated realm; existing sso realm unchanged')
