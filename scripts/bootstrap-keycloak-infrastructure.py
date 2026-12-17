#!/usr/bin/env python3
"""Seed fresh Keycloak database credentials before waiting for GitOps workloads."""
import argparse, json, pathlib, secrets, subprocess, base64
p=argparse.ArgumentParser(description=__doc__)
p.add_argument('recovery',type=pathlib.Path)
p.add_argument('--confirmed-domain')
a=p.parse_args()
if a.recovery.is_symlink() or not a.recovery.is_file() or a.recovery.stat().st_mode & 0o077: raise SystemExit('Recovery file must be private')
root=json.loads(a.recovery.read_text())['root_token']
def run(*args,**kw): return subprocess.run(args,check=True,**kw)
def get(*args): return subprocess.check_output(['oc',*args],text=True).strip()
domain=get('get','ingress.config.openshift.io','cluster','-o','jsonpath={.spec.domain}')
if (a.confirmed_domain if a.confirmed_domain is not None else input('Confirm cluster domain '+domain+': '))!=domain: raise SystemExit('Cancelled')
run('bash',str(pathlib.Path(__file__).resolve().parent/'openbao-configure.sh'),str(a.recovery))
run('oc','-n','keycloak','wait','--for=condition=Ready','secretstore/openbao','--timeout=300s')
def bao(*args,payload=''):
 return subprocess.run(['oc','-n','openbao','exec','-i','openbao-0','--','sh','-ec','IFS= read -r BAO_TOKEN; export BAO_TOKEN BAO_ADDR=http://127.0.0.1:8200; exec bao "$@"','bao',*args],input=root+'\n'+payload,text=True,capture_output=True)
path='secret/keycloak/postgresql'
r=bao('kv','get','-format=json',path)
existing=get('-n','keycloak','get','secret','keycloak-pgsql-user','--ignore-not-found','-o','json')
if r.returncode:
 if 'No value found at' not in r.stdout+r.stderr: raise SystemExit('OpenBao read failed; no changes made')
 if existing: raise SystemExit('Existing DB secret found; migrate using openbao-seed-keycloak.sh instead')
 data=dict(user='keycloak',password=secrets.token_hex(32),dbname='keycloak',host='keycloak-pgsql',port='5432')
 r=bao('kv','put','-cas=0',path,'-',payload=json.dumps(data))
 if r.returncode: raise SystemExit('Credential creation failed; rerun to verify')
else:
 data=json.loads(r.stdout)['data']['data']
 if existing:
  live=json.loads(existing)['data']
  if any(base64.b64decode(live[k]).decode()!=data[k] for k in ('user','password','dbname','host','port')): raise SystemExit('Credential mismatch; refusing rotation')
if any(not data.get(k) for k in ('user','password','dbname','host','port')) or data['dbname']!='keycloak' or data['host']!='keycloak-pgsql' or str(data['port'])!='5432': raise SystemExit('Unexpected database configuration')
run('oc','-n','keycloak','annotate','externalsecret','keycloak-pgsql-user','force-sync='+secrets.token_hex(8),'--overwrite')
run('oc','-n','keycloak','wait','--for=condition=Ready','externalsecret/keycloak-pgsql-user','--timeout=300s')
run('oc','-n','keycloak','rollout','status','deployment/keycloak-pgsql','--timeout=600s')
run('oc','-n','keycloak','wait','--for=condition=Ready','keycloak/keycloak','--timeout=600s')
print('Keycloak infrastructure ready. Verify HTTPS discovery before configuring applications.')
