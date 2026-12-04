#!/usr/bin/env python3
import os
import argparse, base64, getpass, json, ssl, subprocess, urllib.request, urllib.error, urllib.parse
p=argparse.ArgumentParser()
p.add_argument('--sso-url', required=True)
p.add_argument('--trino-url', required=True)
p.add_argument('--ca-file')
p.add_argument('--group-sync-only', action='store_true')
a=p.parse_args()
for url in (a.sso_url,a.trino_url):
    u=urllib.parse.urlsplit(url)
    if u.scheme!='https' or not u.hostname or u.path not in ('','/') or u.query or u.fragment or u.username: p.error('HTTPS origin required')
base=a.sso_url.rstrip('/')
ctx=ssl.create_default_context(cafile=a.ca_file)
realm='data-product-hub'
secret=None if a.group_sync_only else json.loads(subprocess.check_output(['oc','-n','keycloak','get','secret','datamesh-client-credentials','-o','json']))
client_secret=None if a.group_sync_only else base64.b64decode(secret['data']['client-secret']).decode()
token=(os.environ.get('KC_TOKEN') or getpass.getpass('Keycloak admin access token (master realm): ')).strip()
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
    print('Group synchronization client ready')
if a.group_sync_only:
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
