#!/usr/bin/env python3
"""Resume-safe configuration of an already bootstrapped Data Mesh pattern."""
import argparse, base64, getpass, json, os, pathlib, secrets, ssl, subprocess, urllib.request, urllib.parse, urllib.error

p=argparse.ArgumentParser(description=__doc__)
p.add_argument('recovery', type=pathlib.Path)
p.add_argument('--ca-file')
p.add_argument('--demo-users', action='store_true')
p.add_argument('--confirmed-domain')
a=p.parse_args()
os.chdir(pathlib.Path(__file__).resolve().parent.parent)

def run(*args, **kw):
    return subprocess.run(args, check=True, **kw)
def oc(*args):
    return json.loads(subprocess.check_output(['oc',*args,'-o','json']))
def wait(ns, resource, condition='Ready'):
    run('oc','-n',ns,'wait','--for=condition='+condition,resource,'--timeout=300s')
def script(name, *args, **kw):
    run('bash','scripts/'+name,*map(str,args),**kw)

domain=oc('get','ingress.config.openshift.io','cluster')['spec']['domain']
print('Target:',domain,flush=True)
if (a.confirmed_domain if a.confirmed_domain is not None else input('Type cluster domain to confirm: ').strip())!=domain:
    raise SystemExit('Cancelled')
# Keycloak infrastructure is an explicit prerequisite in this repository.
route=oc('-n','keycloak','get','route','keycloak')
base='https://'+route['spec']['host']
if base!='https://sso.'+domain:
    raise SystemExit('Keycloak route differs from pattern issuer; resolve before proceeding')
oc('-n','keycloak','get','secret','keycloak-pgsql-user')
if not a.recovery.is_file() or a.recovery.stat().st_mode & 0o077:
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
    print('Verified',path,flush=True)
    return old

script('openbao-configure.sh',a.recovery)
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
 ('jupyter',dict(token=rnd()),'datamesh-jupyter'),
 ('superset',dict(password=rnd(),secret_key=rnd(),admin_password=rnd()),'datamesh-superset'),
 ('marquez-db',dict(password=rnd()),'datamesh-marquez-db'),
 ('mlflow',dict(password=rnd(),access_key='mlflow-'+secrets.token_hex(6),secret_key=rnd()),'datamesh-mlflow'),
 ('trino-group-sync',{'client-secret':rnd()},'datamesh-trino-group-sync')]:
    ensure('secret/datamesh/'+path,values,target=('datamesh',target))
client=ensure('secret/keycloak/datamesh-clients',{'client-secret':rnd()},target=('keycloak','datamesh-client-credentials'))
ensure('secret/datamesh/trino-oauth2',{'client-secret':client['client-secret']},exact=True,target=('datamesh','datamesh-trino-oauth2'))
for ns in ('datamesh','keycloak'):
    run('oc','-n',ns,'annotate','externalsecret','--all','force-sync='+secrets.token_hex(8),'--overwrite')
script('verify-datamesh-security-secrets.sh')
ctx=ssl.create_default_context(cafile=a.ca_file)
admin=input('Keycloak master admin username [temp-admin]: ').strip() or 'temp-admin'
password=getpass.getpass('Keycloak admin password: ')
def token():
    data=urllib.parse.urlencode(dict(client_id='admin-cli',grant_type='password',username=admin,password=password)).encode()
    with urllib.request.urlopen(base+'/realms/master/protocol/openid-connect/token',data=data,context=ctx,timeout=30) as r: return json.load(r)['access_token']
def realm_exists(t):
    req=urllib.request.Request(base+'/admin/realms/data-product-hub',headers={'Authorization':'Bearer '+t})
    try:
        with urllib.request.urlopen(req,context=ctx,timeout=30): return True
    except urllib.error.HTTPError as e:
        if e.code==404: return False
        raise

t=token(); env=dict(os.environ,KC_TOKEN=t,TRINO_GROUP_SYNC_SECRET=bao('get','secret/datamesh/trino-group-sync')['client-secret'])
args=['--sso-url',base,'--trino-url','https://trino.'+domain]
if a.ca_file: args+=['--ca-file',a.ca_file]
if realm_exists(t): args+=['--group-sync-only']
run('python3','scripts/provision-datamesh-realm.py',*args,env=env)
run('oc','-n','datamesh','rollout','status','deployment/minio','--timeout=600s')
script('openbao-seed-mlflow.sh',a.recovery)
env=dict(os.environ,KC_TOKEN=token())
run('python3','scripts/provision-datamesh-sso.py',str(a.recovery),'--sso-url',base,*(['--ca-file',a.ca_file] if a.ca_file else []),env=env)
if a.demo_users:
    run('python3','scripts/provision-datamesh-users.py',env=dict(os.environ,SSO_URL=base))
print('Configuration complete. Run scripts/validate-pattern.sh; browser and authorization tests remain.')
