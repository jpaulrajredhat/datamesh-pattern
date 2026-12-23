#!/usr/bin/env python3
"""Resume-safe configuration of an already bootstrapped Data Mesh pattern."""
import argparse, base64, getpass, json, os, pathlib, secrets, ssl, subprocess, sys, time
from keycloak_admin import AdminSession

p=argparse.ArgumentParser(description=__doc__)
p.add_argument('recovery', type=pathlib.Path)
p.add_argument('--ca-file')
p.add_argument('--demo-users', action='store_true')
p.add_argument('--confirmed-domain')
a=p.parse_args()
os.chdir(pathlib.Path(__file__).resolve().parents[2])

def run(*args, **kw):
    return subprocess.run(args, check=True, **kw)
def oc(*args):
    return json.loads(subprocess.check_output(['oc',*args,'-o','json']))
def exists(ns, resource, timeout=600):
    deadline=time.monotonic()+timeout
    while time.monotonic()<deadline:
        result=subprocess.run(['oc','-n',ns,'get',resource,'--ignore-not-found','-o','name'],check=True,capture_output=True,text=True)
        if result.stdout.strip(): return
        time.sleep(5)
    raise RuntimeError('Timed out waiting for '+ns+'/'+resource)
def wait(ns, resource, condition='Ready'):
    exists(ns,resource)
    run('oc','-n',ns,'wait','--for=condition='+condition,resource,'--timeout=300s')
def script(name, *args, **kw):
    run('bash','scripts/lib/'+name,*map(str,args),**kw)

domain=oc('get','ingress.config.openshift.io','cluster')['spec']['domain']
print('Target:',domain,flush=True)
if (a.confirmed_domain if a.confirmed_domain is not None else input('Type cluster domain to confirm: ').strip())!=domain:
    raise SystemExit('Cancelled')
# Keycloak infrastructure is an explicit prerequisite in this repository.
exists('keycloak','route/keycloak')
route=oc('-n','keycloak','get','route','keycloak')
base='https://'+route['spec']['host']
if base!='https://sso.'+domain:
    raise SystemExit('Keycloak route differs from pattern issuer; resolve before proceeding')
oc('-n','keycloak','get','secret','keycloak-pgsql-user')
if a.recovery.is_symlink() or not a.recovery.is_file() or a.recovery.stat().st_mode & 0o077:
    raise SystemExit('Initialize/unseal OpenBao first; recovery file must be private (chmod 600)')
root=json.loads(a.recovery.read_text())['root_token']
def bao(command,path,payload=None):
    args=['oc','-n','openbao','exec','-i','openbao-0','--','sh','-ec','IFS= read -r BAO_TOKEN; export BAO_TOKEN BAO_ADDR=http://127.0.0.1:8200; exec bao "$@"','bao','kv',command]
    args+=['-format=json'] if command=='get' else ['-cas=0']
    args+=[path]
    if payload is not None: args+=['-']
    r=subprocess.run(args,input=root+'\n'+(json.dumps(payload) if payload is not None else ''),text=True,capture_output=True)
    if r.returncode:
        if command=='get' and 'No value found at' in r.stdout+r.stderr: return None
        raise RuntimeError('OpenBao operation failed: '+path)
    return json.loads(r.stdout)['data']['data'] if command=='get' else None

targets=[]
def ensure(path, desired, exact=False, target=None):
    old=bao('get',path)
    if old is None:
        if target:
            ns,name=target
            existing=subprocess.check_output(['oc','-n',ns,'get','secret',name,'--ignore-not-found','-o','name'],text=True).strip()
            if existing: raise RuntimeError('Existing Kubernetes credential requires migration: '+name)
        bao('put',path,desired); old=bao('get',path)
    if not all(isinstance(old.get(k),str) and old[k] for k in desired): raise RuntimeError('Incomplete credential: '+path)
    if exact and any(old[k]!=v for k,v in desired.items()): raise RuntimeError('Credential mismatch: '+path)
    for k in ('user','dbname','S3_URL'):
        if k in desired and old[k]!=desired[k]:
            raise RuntimeError('Unexpected fixed configuration: '+path+'/'+k)
    if target:
        ns,name=target
        targets.append((path,ns,name,tuple(desired)))
        live=subprocess.check_output(['oc','-n',ns,'get','secret',name,'--ignore-not-found','-o','json'],text=True).strip()
        if live:
            data=json.loads(live)['data']
            # Kubernetes keys on these base credential secrets are identical to KV keys.
            for k in desired:
                if k not in data or base64.b64decode(data[k]).decode()!=old[k]:
                    raise RuntimeError('Existing Kubernetes credential differs; review '+ns+'/'+name)

    print('Verified',path,flush=True)
    return old

for ns in ('keycloak','datamesh'): wait(ns,'secretstore/openbao')
rnd=lambda: secrets.token_hex(32)
pg=oc('-n','keycloak','get','secret','keycloak-pgsql-user')['data']
ensure('secret/keycloak/postgresql',{k:base64.b64decode(pg[k]).decode() for k in ('user','password','dbname','host','port')},exact=True)
for path,values,target in [
 ('postgres',dict(user='airflow',dbname='airflow',password=rnd(),admin=rnd()),'datamesh-postgres'),
 ('iceberg-db',dict(user='iceberg',dbname='iceberg_catalog',password=rnd(),admin=rnd()),'datamesh-iceberg-db'),
 ('minio',dict(AWS_ACCESS_KEY_ID='datameshadmin',AWS_SECRET_ACCESS_KEY=rnd(),S3_URL='http://minio:9000'),'minio-credentials'),
 ('trino',dict(TRINO_SHARED_SECRET=rnd()),'datamesh-trino'),
 ('airflow',dict(password=rnd(),fernet=base64.urlsafe_b64encode(secrets.token_bytes(32)).decode(),web_secret=rnd(),admin_password=rnd()),'datamesh-airflow'),
 ('superset',dict(password=rnd(),secret_key=rnd(),admin_password=rnd()),'datamesh-superset'),
 ('marquez-db',dict(password=rnd()),'datamesh-marquez-db'),
 ('mlflow',dict(password=rnd(),access_key='mlflow-'+secrets.token_hex(6),secret_key=rnd()),'datamesh-mlflow'),
 ('trino-group-sync',{'client-secret':rnd()},'trino-group-sync')]:
    ensure('secret/datamesh/'+path,values,target=('datamesh',target))
client=ensure('secret/keycloak/datamesh-clients',{'client-secret':rnd()},target=('keycloak','datamesh-client-credentials'))
ensure('secret/datamesh/trino-oauth2',{'client-secret':client['client-secret']},exact=True,target=('datamesh','datamesh-trino-oauth2'))
# Standalone notebook deployment is optional; JupyterHub is the default.
if subprocess.check_output(['oc','-n','datamesh','get','externalsecret','datamesh-jupyter',
                            '--ignore-not-found','-o','name'],text=True).strip():
    ensure('secret/datamesh/jupyter',dict(token=rnd()),target=('datamesh','datamesh-jupyter'))
# Wait for base secrets before starting dependent provisioning. Do not wait for
# OAuth secrets here: the SSO step below must first create their backing values.
for path,ns,name,keys in targets:
    exists(ns,'externalsecret/'+name)
    run('oc','-n',ns,'annotate','externalsecret',name,'force-sync='+secrets.token_hex(8),'--overwrite')
    wait(ns,'externalsecret/'+name)
    expected=bao('get',path)
    deadline=time.monotonic()+180
    while time.monotonic()<deadline:
        raw=subprocess.check_output(['oc','-n',ns,'get','secret',name,'--ignore-not-found','-o','json'],text=True)
        actual=json.loads(raw).get('data',{}) if raw.strip() else {}
        if all(k in actual and base64.b64decode(actual[k]).decode()==expected[k] for k in keys):
            break
        time.sleep(5)
    else:
        raise RuntimeError('Secret does not match OpenBao: '+ns+'/'+name)
    print('Synced',ns+'/'+name,flush=True)
for name in ('datamesh-airflow-oauth','datamesh-superset-oauth','datamesh-jupyterhub',
             'datamesh-mlflow-oauth','datamesh-marquez-oauth'):
    exists('datamesh','externalsecret/'+name)
script('verify-datamesh-security-secrets.sh')
ctx=ssl.create_default_context(cafile=a.ca_file)
# Keycloak CR readiness alone does not establish ingress/DNS readiness.
import urllib.request, urllib.error
deadline=time.monotonic()+300
while time.monotonic()<deadline:
    try:
        with urllib.request.urlopen(base+'/realms/master/.well-known/openid-configuration',context=ctx,timeout=10) as response:
            if json.load(response)['issuer']!=base+'/realms/master':
                raise RuntimeError('Keycloak master issuer mismatch')
        break
    except (OSError, urllib.error.URLError):
        time.sleep(5)
else: raise RuntimeError('Keycloak HTTPS discovery unavailable; verify route, service and CA')
admin=input('Keycloak master admin username [temp-admin]: ').strip() or 'temp-admin'
password=getpass.getpass('Keycloak admin password: ')
credentials=dict(username=admin,password=password)
session=AdminSession(base,ctx,credentials=credentials)
# The installer passes admin credentials via stdin only, never process arguments or files.
admin_input=json.dumps(credentials)
env=dict(os.environ,TRINO_GROUP_SYNC_SECRET=bao('get','secret/datamesh/trino-group-sync')['client-secret'])
env.pop('KC_TOKEN',None)
args=['--sso-url',base,'--trino-url','https://trino.'+domain,'--admin-stdin']
if a.ca_file: args+=['--ca-file',a.ca_file]
if session.request('GET','/admin/realms/data-product-hub',missing=True) is not None:
    args+=['--group-sync-only']
run(sys.executable,'scripts/lib/provision-datamesh-realm.py',*args,env=env,input=admin_input,text=True)
exists('datamesh','deployment/minio')
run('oc','-n','datamesh','rollout','status','deployment/minio','--timeout=600s')
script('configure-minio-mlflow.sh',a.recovery)
# Routes may appear before admission. Wait for each actual TLS route.
for route_name in ('airflow-webserver','superset','jupyterhub','mlflow','marquez-web'):
    exists('datamesh','route/'+route_name)
    deadline=time.monotonic()+300
    while time.monotonic()<deadline:
        route=oc('-n','datamesh','get','route',route_name)
        host=route['spec']['host']
        if route['spec'].get('tls') and any(i.get('host')==host and any(c.get('type')=='Admitted' and c.get('status')=='True' for c in i.get('conditions',[])) for i in route.get('status',{}).get('ingress',[])):
            break
        time.sleep(5)
    else: raise RuntimeError('TLS route not admitted: '+route_name)
ca_args=['--ca-file',a.ca_file] if a.ca_file else []
run(sys.executable,'scripts/lib/provision-datamesh-sso.py',str(a.recovery),'--sso-url',base,'--admin-stdin',*ca_args,input=admin_input,text=True)
# Demo user password prompts must use the real terminal, not the piped admin JSON.
if a.demo_users:
    run(sys.executable,'scripts/lib/provision-datamesh-users.py','--admin-stdin',*ca_args,
        env=dict(os.environ,SSO_URL=base),input=admin_input,text=True)
print('Configuration complete. Run scripts/validate-pattern.sh; browser and authorization tests remain.')
