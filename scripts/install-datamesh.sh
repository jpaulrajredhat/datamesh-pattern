#!/usr/bin/env bash
# Interactive fresh-cluster installer; rerun with --resume after a failed stage.
set -euo pipefail
set +x
cd "$(dirname "$0")/.."
mode=${1:-}; recovery=${2:-}
[[ "$mode" == --install || "$mode" == --resume ]] && [[ "$recovery" == /* ]] || { echo 'Usage: install-datamesh.sh --install|--resume /absolute/private/recovery.json [--demo-users] [--ca-file /path/ca.pem]' >&2; exit 1; }
shift 2
for c in oc jq helm git python3 openssl; do command -v "$c" >/dev/null; done
context=$(oc config current-context)
cfg=$(mktemp)
chmod 600 "$cfg"
trap 'rm -f "$cfg"' EXIT
oc config view --raw --flatten --minify > "$cfg"
export KUBECONFIG="$cfg"
domain=$(oc get ingress.config.openshift.io cluster -o jsonpath='{.spec.domain}')
[[ -n "$domain" ]]
printf 'Context: %s\nDomain: %s\n' "$context" "$domain"
read -r -p 'Type cluster domain to confirm: ' answer
[[ "$answer" == "$domain" ]] || { echo 'Cancelled' >&2; exit 1; }
# Bind a private recovery path to the cluster before initialization. Do not reuse
# existing recovery material without a binding made by this installer.
cluster_id=$(oc get clusterversion version -o jsonpath='{.spec.clusterID}')
python3 - "$recovery" "$cluster_id" "$PWD" "$mode" <<'PY'
import os, pathlib, sys
p=pathlib.Path(sys.argv[1])
cluster, repo, mode=sys.argv[2:]
if not cluster or p.is_symlink() or not p.parent.is_dir() or p.parent.stat().st_mode & 0o077:
    raise SystemExit('Recovery directory must exist, be private (0700), and not contain a symlink recovery file')
if pathlib.Path(repo).resolve() in (p.resolve(), *p.resolve().parents):
    raise SystemExit('Recovery file must be outside the Git repository')
binding=p.with_name(p.name+'.cluster-id')
if binding.is_symlink():
    raise SystemExit('Unsafe cluster binding symlink')
if binding.exists():
    if not binding.is_file() or binding.stat().st_mode & 0o077 or binding.read_text().strip()!=cluster:
        raise SystemExit('Recovery path belongs to another cluster or is not private')
elif p.exists() or mode=='--resume':
    raise SystemExit('No installer cluster binding: use the documented staged procedure')
else:
    fd=os.open(binding,os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600)
    with os.fdopen(fd,'w') as f: f.write(cluster+'\n')
if p.exists() and (not p.is_file() or p.stat().st_mode & 0o077):
    raise SystemExit('Recovery file must be private (0600)')
PY
stage=preflight
trap 'echo "FAIL: $stage (line $LINENO). Resolve the error before resuming." >&2' ERR
# Do not install over an existing Hive-based deployment.
legacy=''
existing_datamesh=$(oc get namespace datamesh --ignore-not-found -o name)
if [[ -n "$existing_datamesh" ]]; then
  legacy=$(oc -n datamesh get deployments,pvc --ignore-not-found -o name)
fi
if grep -qi hive-metastore <<< "$legacy"; then echo 'Existing Hive resources detected; use a fresh cluster.' >&2; exit 1; fi
[[ -f charts/all/datamesh/charts/iceberg-rest-db/templates/deployment.yaml ]] || { echo 'Iceberg chart missing; use the complete R12 source.' >&2; exit 1; }
if [[ "$mode" == --install ]]; then
  stage=bootstrap
  # A fresh install must never adopt existing credentials or data.
  existing=$(oc get namespace datamesh keycloak openbao --ignore-not-found -o name)
  if [[ -n "$existing" ]]; then
    echo 'Existing application namespace detected. Use --resume only for an installation started by this installer, or use a fresh cluster.' >&2
    exit 1
  fi
  [[ ! -e "$recovery" ]] || { echo 'Recovery file exists; use --resume.' >&2; exit 1; }
  bash scripts/deploy-datamesh.sh --bootstrap
else
  bash scripts/deploy-datamesh.sh
fi
stage=operators
for crd in keycloaks.k8s.keycloak.org externalsecrets.external-secrets.io secretstores.external-secrets.io; do
  for ((i=0;i<120;i++)); do oc get crd "$crd" >/dev/null 2>&1 && break; sleep 5; done
  oc wait --for=condition=Established "crd/$crd" --timeout=120s
done
stage=openbao
rc=0
bash scripts/openbao-bootstrap.sh "$recovery" || rc=$?
if [[ "$rc" == 2 ]]; then
  echo 'Back up recovery material securely. Enter two distinct unseal shares interactively.'
  for ((i=0;i<3;i++)); do
    rc=0; state=$(oc -n openbao exec openbao-0 -- bao status -format=json) || rc=$?
    [[ "$rc" == 0 || "$rc" == 2 ]] || exit "$rc"
    [[ $(jq -r '.sealed' <<<"$state") == true ]] || break
    oc -n openbao exec -it openbao-0 -- bao operator unseal
  done
  bash scripts/openbao-bootstrap.sh "$recovery"
elif [[ "$rc" != 0 ]]; then exit "$rc"; fi
stage=keycloak
# Wait for GitOps to create the prerequisite objects, not for secret-dependent pods.
for resource in secretstore/openbao externalsecret/keycloak-pgsql-user keycloak/keycloak deployment/keycloak-pgsql route/keycloak; do
  for ((i=0;i<120;i++)); do oc -n keycloak get "$resource" >/dev/null 2>&1 && break; sleep 5; done
  oc -n keycloak get "$resource" -o name
done
python3 scripts/bootstrap-keycloak-infrastructure.py "$recovery" --confirmed-domain "$domain"
stage=application-configuration
for resource in secretstore/openbao externalsecret/datamesh-iceberg-db; do
  for ((i=0;i<120;i++)); do oc -n datamesh get "$resource" >/dev/null 2>&1 && break; sleep 5; done
  oc -n datamesh get "$resource" -o name
done
echo 'Use the operator-generated Keycloak administrator credentials when prompted.'
python3 scripts/configure-datamesh.py "$recovery" --confirmed-domain "$domain" "$@"
stage=validation
bash scripts/validate-pattern.sh
printf 'PASS: installation stages and infrastructure checks completed.\nSKIP: browser SSO, per-user SQL authorization, Iceberg write/read, DAG execution and lineage require functional validation.\n'
