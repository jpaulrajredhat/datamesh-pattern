#!/usr/bin/env python3
import argparse, os, getpass, json, ssl, urllib.request, urllib.error
p=argparse.ArgumentParser()
p.add_argument('--sso-url', required=True)
p.add_argument('--route-url', required=True)
p.add_argument('--ca-file')
a=p.parse_args()
from urllib.parse import urlsplit
for url in (a.sso_url,a.route_url):
    u=urlsplit(url)
    if u.scheme!='https' or not u.hostname or u.username or u.path not in ('','/') or u.query or u.fragment: p.error('HTTPS origin required')
token=os.environ.get('KC_TOKEN') or getpass.getpass('Keycloak master admin token: ')
ctx=ssl.create_default_context(cafile=a.ca_file)
root=a.sso_url.rstrip('/')+'/admin/realms/data-product-hub'
def req(method,path,data=None):
    r=urllib.request.Request(root+path,data=None if data is None else json.dumps(data).encode(),method=method,headers={'Authorization':'Bearer '+token,'Content-Type':'application/json'})
    try:
        with urllib.request.urlopen(r,context=ctx,timeout=30) as f:
            b=f.read(); return json.loads(b) if b else None
    except urllib.error.HTTPError as e: raise SystemExit(f'{method} {path}: HTTP {e.code}') from None
if req('GET','/clients?clientId=marquez'): raise SystemExit('Client exists; review in Keycloak console; no overwrite')
req('POST','/clients',{'clientId':'marquez','enabled':True,'protocol':'openid-connect','publicClient':False,'standardFlowEnabled':True,'directAccessGrantsEnabled':False,'serviceAccountsEnabled':False,'redirectUris':[a.route_url.rstrip('/')+'/oauth2/callback'],'attributes':{'pkce.code.challenge.method':'S256'},'protocolMappers':[{'name':'groups','protocol':'openid-connect','protocolMapper':'oidc-group-membership-mapper','config':{'full.path':'true','id.token.claim':'true','access.token.claim':'true','userinfo.token.claim':'true','claim.name':'groups'}},{'name':'marquez-audience','protocol':'openid-connect','protocolMapper':'oidc-audience-mapper','config':{'included.client.audience':'marquez','id.token.claim':'true','access.token.claim':'true'}}]})
print('Client created. Copy its secret from Keycloak Credentials into the OpenBao seed prompt.')
