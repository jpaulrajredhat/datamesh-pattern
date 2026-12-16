#!/usr/bin/env bash
# Interactive fresh-cluster installer; rerun with --resume after a failed stage.
set -euo pipefail
set +x
cd "$(dirname "$0")/.."
mode=${1:-}; recovery=${2:-}
[[ "$mode" == --install || "$mode" == --resume ]] && [[ "$recovery" == /* ]] || { echo 'Usage: install-datamesh.sh --install|--resume /absolute/private/recovery.json [--demo-users] [--ca-file /path/ca.pem]' >&2; exit 1; }
shift 2
for c in oc jq helm git python3; do command -v "$c" >/dev/null; done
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
[[ ! -L "$recovery" && -d $(dirname "$recovery") ]]
if [[ -e "$recovery" ]]; then
  python3 - "$recovery" <<'PY'
import pathlib,sys
p=pathlib.Path(sys.argv[1]); assert p.is_file() and not p.stat().st_mode & 0o077, 'Recovery file must be private'
PY
fi
stage=preflight
trap 'echo "FAIL: $stage (line $LINENO). Resolve the error before resuming." >&2' ERR
# Do not install over an existing Hive-based deployment.
legacy=$(oc -n datamesh get deployments,pvc --ignore-not-found -o name 2>/dev/null || true)
if grep -qi hive-metastore <<< "$legacy"; then echo 'Existing Hive resources detected; use a fresh cluster.' >&2; exit 1; fi
[[ -f charts/all/datamesh/charts/iceberg-rest-db/templates/deployment.yaml ]] || { echo 'Apply the complete 7G.6 git patch, including renamed files, first.' >&2; exit 1; }
if [[ "$mode" == --install ]]; then
  stage=bootstrap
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
  for ((i=0;i<2;i++)); do oc -n openbao exec -it openbao-0 -- bao operator unseal; done
  bash scripts/openbao-bootstrap.sh "$recovery"
elif [[ "$rc" != 0 ]]; then exit "$rc"; fi
stage=keycloak
# Wait for GitOps to create the prerequisite objects, not for secret-dependent pods.
for resource in secretstore/openbao externalsecret/keycloak-pgsql-user keycloak/keycloak deployment/keycloak-pgsql; do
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
