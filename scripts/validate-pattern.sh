#!/usr/bin/env bash
# Validation for native and ACM-local Data Mesh; not a functional certification.
set -uo pipefail
set +x
cd "$(dirname "$0")/.."
case "${1:-}" in
  --help|-h) echo 'Usage: validate-pattern.sh [--preflight | --core KEYCLOAK_USER_UUID]'; exit 0 ;;
  --preflight) [[ $# == 1 ]] || exit 1
    exec bash scripts/lib/preflight.sh ;;
  --core) [[ $# == 2 ]] || { echo 'Supply mesh-admin Keycloak UUID' >&2; exit 1; }
    exec bash scripts/lib/verify-datamesh-core.sh "$2" ;;
  '') [[ $# == 0 ]] || exit 1 ;;
  *) echo 'Unknown validation option' >&2; exit 1 ;;
esac
failures=0
check() {
  local name=$1
  shift
  if "$@"; then printf 'PASS: %s\n' "$name"
  else printf 'FAIL: %s\n' "$name" >&2; failures=$((failures+1)); fi
}
cluster_health() {
  oc get clusteroperators -o json | jq -e '
    (.items|length)>0 and all(.items[];
      any(.status.conditions[]; .type=="Available" and .status=="True") and
      any(.status.conditions[]; .type=="Degraded" and .status=="False"))' >/dev/null &&
  oc get nodes -o json | jq -e '
    (.items|length)>0 and all(.items[];
      any(.status.conditions[]; .type=="Ready" and .status=="True") and
      any(.status.conditions[]; .type=="DiskPressure" and .status=="False") and
      any(.status.conditions[]; .type=="MemoryPressure" and .status=="False") and
      any(.status.conditions[]; .type=="PIDPressure" and .status=="False"))' >/dev/null
}
expected() {
  local ns=$1 kind=$2 name
  shift 2
  for name in "$@"; do
    oc -n "$ns" get "$kind/$name" -o name >/dev/null || return 1
  done
}
secrets_ready() {
  local ns=$1; shift
  expected "$ns" externalsecret "$@" &&
  oc -n "$ns" wait --for=condition=Ready secretstore/openbao --timeout=300s &&
  oc -n "$ns" wait --for=condition=Ready externalsecret --all --timeout=300s
}
rollouts() {
  local ns=$1 d; shift
  expected "$ns" deployment "$@" || return 1
  for d in "$@"; do
    oc -n "$ns" rollout status "deployment/$d" --timeout=600s || return 1
    oc -n "$ns" get "deployment/$d" -o json | jq -e '
      (.spec.replicas // 1)>0 and (.status.availableReplicas // 0)==(.spec.replicas // 1)' >/dev/null || return 1
  done
}
pvcs() {
  local ns=$1 name; shift
  expected "$ns" pvc "$@" || return 1
  for name in "$@"; do
    [[ $(oc -n "$ns" get "pvc/$name" -o jsonpath='{.status.phase}') == Bound ]] || return 1
  done
}
argo_health() {
  local end=$((SECONDS + 300)) info ns count
  local apps=()
  info=$(PYTHONPATH=scripts/lib python3 -c 'import json; from cluster_session import require_pattern; print(json.dumps(require_pattern()))') || return 1
  ns=$(jq -er '.namespace' <<< "$info") || return 1
  while IFS= read -r app; do apps+=("$app"); done < <(jq -r '.apps[]' <<< "$info")
  count=${#apps[@]}
  while (( SECONDS < end )); do
    if oc -n "$ns" get applications.argoproj.io "${apps[@]}" -o json | jq -e --argjson count "$count" '
       (.items|length)==$count and all(.items[]; .status.sync.status=="Synced" and .status.health.status=="Healthy")' >/dev/null; then
      return 0
    fi
    sleep 5
  done
  oc -n "$ns" get applications.argoproj.io
  return 1
}
no_legacy() {
  local resources
  resources=$(oc -n datamesh get deployment,svc,pvc,externalsecret -o name) || return 1
  ! grep -Ei 'hive-metastore|datamesh-hive-db' <<< "$resources"
}
catalog_config() {
  local cfg
  cfg=$(oc -n datamesh get configmap trino-catalog -o jsonpath='{.data.iceberg\.properties}') || return 1
  grep -Fxq 'iceberg.catalog.type=rest' <<< "$cfg" &&
  grep -Fxq 'iceberg.rest-catalog.uri=http://iceberg-rest.datamesh.svc.cluster.local:8181' <<< "$cfg" &&
  ! grep -q 'hive.metastore.uri' <<< "$cfg"
}
airflow_imports() {
  oc -n datamesh exec deployment/airflow -c scheduler -- airflow dags list-import-errors --output=json |
    jq -e 'type=="array" and length==0' >/dev/null
}
warehouse() {
  oc -n datamesh exec deployment/minio -c configure-mc -- mc --config-dir /tmp/mc-config stat "local/$1" >/dev/null
}
check 'cluster and node conditions' cluster_health
check 'OpenBao initialized and unsealed' bash -o pipefail -c 'oc -n openbao exec openbao-0 -- bao status -format=json | jq -e ".initialized==true and .sealed==false" >/dev/null'
check 'Data Mesh ExternalSecrets' secrets_ready datamesh openbao-smoke-test datamesh-postgres datamesh-iceberg-db minio-credentials datamesh-trino datamesh-airflow datamesh-airflow-oauth datamesh-jupyterhub datamesh-marquez-db datamesh-marquez-oauth datamesh-mlflow datamesh-mlflow-oauth datamesh-superset datamesh-superset-oauth datamesh-trino-oauth2 trino-group-sync
check 'Keycloak ExternalSecrets' secrets_ready keycloak openbao-smoke-test datamesh-client-credentials keycloak-pgsql-user
check 'matching OAuth2 credentials' bash scripts/lib/verify-datamesh-security-secrets.sh
check 'Keycloak PostgreSQL rollout' rollouts keycloak keycloak-pgsql
check 'Keycloak CR ready' oc -n keycloak wait --for=condition=Ready keycloak/keycloak --timeout=600s
check 'Data Mesh deployment rollouts' rollouts datamesh airflow airflow-postgres datamesh-iceberg-rest datamesh-iceberg-rest-db datamesh-jupyterhub datamesh-jupyterhub-proxy dbt-rest-api marquez marquez-auth-proxy marquez-web minio mlflow mlflow-auth-proxy mlflow-postgres opal-client opal-server postgres postgres-marquez superset superset-db trino trino-worker
check 'Data Mesh persistent volumes' pvcs datamesh airflow-dags-pvc airflow-logs-pvc airflow-postgres datamesh-jupyterhub-db iceberg-rest-db-postgres-pvc marquez-postgres-pvc minio-pvc mlflow-postgres postgres-pvc superset-postgres-data
check 'Keycloak persistent volume' pvcs keycloak keycloak-pgsql-data
check 'OpenBao persistent volume' pvcs openbao data-openbao-0
check 'no legacy Hive resources' no_legacy
check 'Trino configured for Iceberg REST' catalog_config
check 'MinIO warehouse bucket' warehouse warehouse
check 'MinIO MLflow artifacts bucket' warehouse mlflow-artifacts
check 'Airflow database' oc -n datamesh exec deployment/airflow -c scheduler -- airflow db check
check 'Airflow DAG import errors empty' airflow_imports
check 'Data Mesh GitOps applications Synced/Healthy' argo_health
printf '\nSKIP: browser SSO; notebook spawn/persistence; authenticated SQL reads/writes; regional policy and masking; DAG execution; lineage; Superset and MLflow functional tests.\n'
printf 'Infrastructure failures: %s\n' "$failures"
(( failures == 0 ))
