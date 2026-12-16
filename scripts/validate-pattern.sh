#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
oc get nodes
oc get clusteroperators -o json | jq -e 'all(.items[]; any(.status.conditions[]; .type=="Available" and .status=="True") and any(.status.conditions[]; .type=="Degraded" and .status=="False"))' >/dev/null
oc get nodes -o json | jq -e 'all(.items[]; any(.status.conditions[]; .type=="Ready" and .status=="True") and any(.status.conditions[]; .type=="DiskPressure" and .status=="False"))' >/dev/null
for ns in datamesh keycloak; do
  oc -n "$ns" get externalsecrets -o json | jq -e '.items | length>0' >/dev/null
  oc -n "$ns" wait --for=condition=Ready externalsecret --all --timeout=300s
  oc -n "$ns" get pvc,pods,route
 done
bash scripts/verify-datamesh-security-secrets.sh
for d in $(oc -n datamesh get deployments -o name); do
  oc -n datamesh rollout status "$d" --timeout=600s
done
oc get applications.argoproj.io -A
oc -n datamesh exec deployment/airflow -c scheduler -- airflow db check
oc -n datamesh exec deployment/airflow -c scheduler -- airflow dags list-import-errors
oc -n datamesh exec deployment/minio -c configure-mc -- mc --config-dir /tmp/mc-config ls local/mlflow-artifacts
printf '\nInfrastructure and rollout checks completed. Review DAG import output and Argo health. Browser SSO, Trino user authorization, DAG execution and lineage require functional tests.\n'
