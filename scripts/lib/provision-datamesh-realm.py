#!/usr/bin/env python3
import os
import argparse, base64, getpass, json, ssl, subprocess, urllib.request, urllib.error, urllib.parse
from keycloak_admin import AdminSession, add_admin_args
p=argparse.ArgumentParser()
p.add_argument('--sso-url', required=True)
p.add_argument('--trino-url', required=True)
p.add_argument('--ca-file')
p.add_argument('--group-sync-only', action='store_true')
add_admin_args(p)
a=p.parse_args()
for url in (a.sso_url,a.trino_url):
    u=urllib.parse.urlsplit(url)
    if u.scheme!='https' or not u.hostname or u.path not in ('','/') or u.query or u.fragment or u.username: p.error('HTTPS origin required')
base=a.sso_url.rstrip('/')
ctx=ssl.create_default_context(cafile=a.ca_file)
realm='data-product-hub'
secret=json.loads(subprocess.check_output(['oc','-n','keycloak','get','secret','datamesh-client-credentials','-o','json']))
client_secret=base64.b64decode(secret['data']['client-secret']).decode()
session=AdminSession.from_args(base,ctx,a)
def req(method,path,data=None,missing=False):
    return session.request(method,path,data,missing)
root='/admin/realms/'+realm
def provision_sync():
    sync_secret=os.environ.get('TRINO_GROUP_SYNC_SECRET') or getpass.getpass('OpenBao trino-group-sync client secret: ')
    if not sync_secret: raise SystemExit('Empty secret')
    matches=req('GET',root+'/clients?clientId=trino-group-sync')
    if not matches:
        req('POST',root+'/clients',{'clientId':'trino-group-sync','enabled':True,'protocol':'openid-connect','publicClient':False,'secret':sync_secret,'standardFlowEnabled':False,'directAccessGrantsEnabled':False,'serviceAccountsEnabled':True,'fullScopeAllowed':True})
        matches=req('GET',root+'/clients?clientId=trino-group-sync')
    if len(matches)!=1: raise RuntimeError('Ambiguous client')
    client=matches[0]
    if not client.get('serviceAccountsEnabled') or client.get('publicClient') or client.get('standardFlowEnabled') or client.get('directAccessGrantsEnabled'): raise RuntimeError('Unsafe existing client configuration')
    cid=client['id']
    if req('GET',root+'/clients/'+cid+'/client-secret')['value'] != sync_secret: raise RuntimeError('Existing client secret mismatch; refusing rotation')
    account=req('GET',root+'/clients/'+cid+'/service-account-user')['id']
    management=req('GET',root+'/clients?clientId=realm-management')[0]['id']
    roles=[req('GET',root+'/clients/'+management+'/roles/'+name) for name in ('view-users','query-groups')]
    req('POST',root+'/users/'+account+'/role-mappings/clients/'+management,roles)
    # Keycloak 26.6 requires a self audience for introspection and an
    # explicit administrative API scope for custom service accounts.
    client_path=root+'/clients/'+cid
    mapper_path=client_path+'/protocol-mappers/models'
    desired={'name':'group-sync-audience','protocol':'openid-connect','protocolMapper':'oidc-audience-mapper','consentRequired':False,'config':{'included.client.audience':'trino-group-sync','access.token.claim':'true','id.token.claim':'false'}}
    existing=[m for m in req('GET',mapper_path) if m.get('name')==desired['name']]
    if len(existing)>1: raise RuntimeError('Ambiguous audience mapper')
    if not existing:
        req('POST',mapper_path,desired)
    elif any(existing[0].get(k)!=v for k,v in desired.items() if k!='config') or any(existing[0].get('config',{}).get(k)!=v for k,v in desired['config'].items()):
        req('PUT',mapper_path+'/'+existing[0]['id'],{**existing[0],**desired})
    scopes=[s for s in req('GET',root+'/client-scopes') if s['name']=='kc-admin-api']
    if len(scopes)>1: raise RuntimeError('Ambiguous kc-admin-api scope')
    if scopes:
        sid=scopes[0]['id']
        if sid not in {s['id'] for s in req('GET',client_path+'/default-client-scopes')}:
            req('PUT',client_path+'/default-client-scopes/'+sid)
    else:
        print('kc-admin-api scope unavailable; validating legacy API behavior')
    issuer=base+'/realms/'+realm
    def oauth(endpoint, fields):
        request=urllib.request.Request(issuer+'/protocol/openid-connect/'+endpoint,data=urllib.parse.urlencode(fields).encode(),headers={'Accept':'application/json'})
        try:
            with urllib.request.urlopen(request,context=ctx,timeout=30) as response:
                return json.load(response)
        except urllib.error.HTTPError as exc:
            raise RuntimeError(f'OAuth {endpoint}: HTTP {exc.code}') from None
    credentials={'client_id':'trino-group-sync','client_secret':sync_secret}
    access=oauth('token',{**credentials,'grant_type':'client_credentials'})['access_token']
    if oauth('token/introspect',{**credentials,'token':access}).get('active') is not True:
        raise RuntimeError('Group sync token introspection failed')
    for endpoint in ('users?first=0&max=1','groups?first=0&max=1'):
        request=urllib.request.Request(base+root+'/'+endpoint,headers={'Authorization':'Bearer '+access,'Accept':'application/json'})
        try:
            with urllib.request.urlopen(request,context=ctx,timeout=30) as response:
                if not isinstance(json.load(response),list): raise RuntimeError('Unexpected Admin API response')
        except urllib.error.HTTPError as exc:
            raise RuntimeError(f'Group sync Admin API {endpoint}: HTTP {exc.code}') from None
    print('Group synchronization client ready; introspection and Admin APIs verified')
if a.group_sync_only:
    # Resume verifies the existing realm before administering group sync.
    if not req('GET',root).get('enabled'):
        raise RuntimeError('Existing Data Mesh realm is disabled')
    matches=[c for c in req('GET',root+'/clients?clientId=trino') if c['clientId']=='trino']
    if len(matches)!=1:
        raise RuntimeError('Expected exactly one Trino client')
    cid=matches[0]['id']
    client=req('GET',root+'/clients/'+cid)
    if not client.get('enabled') or client.get('publicClient') or not client.get('standardFlowEnabled') or client.get('directAccessGrantsEnabled') or client.get('serviceAccountsEnabled') or client.get('redirectUris')!=[a.trino_url.rstrip('/')+'/oauth2/callback']:
        raise RuntimeError('Review existing Trino client configuration')
    if req('GET',root+'/clients/'+cid+'/client-secret')['value']!=client_secret:
        raise RuntimeError('Trino client credential mismatch; refusing rotation')
    for path in ('/datamesh-admin','/mortgage','/fraud/NA','/fraud/EU','/fraud/APAC'):
        req('GET',root+'/group-by-path'+urllib.parse.quote(path,safe='/'))
    provision_sync()
    raise SystemExit(0)
if req('GET',root,missing=True) is not None:
    raise SystemExit('Realm already exists; refusing to overwrite. Review existing realm manually.')
mapper={'name':'groups','protocol':'openid-connect','protocolMapper':'oidc-group-membership-mapper','consentRequired':False,'config':{'full.path':'true','id.token.claim':'true','access.token.claim':'true','userinfo.token.claim':'true','claim.name':'groups'}}
trino={'clientId':'trino','enabled':True,'protocol':'openid-connect','publicClient':False,'secret':client_secret,'standardFlowEnabled':True,'directAccessGrantsEnabled':False,'serviceAccountsEnabled':False,'redirectUris':[a.trino_url.rstrip('/')+'/oauth2/callback'],'protocolMappers':[mapper]}
# UI/API clients disabled until their exact callback and audience configuration is known.
clients=[trino,{'clientId':'dataproduct-web','enabled':False,'publicClient':True,'protocol':'openid-connect','standardFlowEnabled':True,'directAccessGrantsEnabled':False,'attributes':{'pkce.code.challenge.method':'S256'},'protocolMappers':[mapper]},{'clientId':'dataproduct-api','enabled':False,'bearerOnly':True,'protocol':'openid-connect'}]
req('POST','/admin/realms',{'realm':realm,'enabled':True,'sslRequired':'all','registrationAllowed':False,'clients':clients,'groups':[{'name':'datamesh-admin'},{'name':'mortgage'},{'name':'fraud','subGroups':[{'name':r} for r in ('NA','EU','APAC')]}]})
print('Created dedicated realm; existing sso realm unchanged')

provision_sync()
