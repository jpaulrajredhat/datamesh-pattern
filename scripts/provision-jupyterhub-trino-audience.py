#!/usr/bin/env python3
import argparse, getpass, json, os, ssl, urllib.request, urllib.parse
p=argparse.ArgumentParser(); p.add_argument('--sso-url',required=True); p.add_argument('--ca-file'); a=p.parse_args()
u=urllib.parse.urlsplit(a.sso_url)
if u.scheme!='https' or not u.hostname or u.username or u.path not in ('','/') or u.query or u.fragment: p.error('HTTPS origin required')
base=a.sso_url.rstrip('/')+'/admin/realms/data-product-hub'
token=os.environ.get('KC_TOKEN') or getpass.getpass('Keycloak admin token: ')
ctx=ssl.create_default_context(cafile=a.ca_file)
def req(method,path,data=None):
    r=urllib.request.Request(base+path,method=method,data=json.dumps(data).encode() if data is not None else None,headers={'Authorization':'Bearer '+token,'Content-Type':'application/json'})
    with urllib.request.urlopen(r,context=ctx,timeout=30) as f:
        b=f.read(); return json.loads(b) if b else None
clients=req('GET','/clients?clientId=jupyterhub')
if len(clients)!=1 or clients[0]['clientId']!='jupyterhub': raise SystemExit('Expected exactly one JupyterHub client')
path='/clients/'+clients[0]['id']+'/protocol-mappers/models'
mapper={'name':'datamesh-trino-audience','protocol':'openid-connect','protocolMapper':'oidc-audience-mapper','consentRequired':False,'config':{'included.client.audience':'trino','access.token.claim':'true','id.token.claim':'false'}}
existing=[m for m in req('GET',path) if m['name']==mapper['name']]
if existing:
    if len(existing)!=1 or existing[0]['protocolMapper']!=mapper['protocolMapper'] or any(existing[0]['config'].get(k)!=v for k,v in mapper['config'].items()): raise SystemExit('Existing mapper differs; review manually')
else: req('POST',path,mapper)
print('JupyterHub Trino access-token audience ready')
