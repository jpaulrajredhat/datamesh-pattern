#!/usr/bin/env bash
set -euo pipefail
oc -n datamesh wait --for=condition=Ready secretstore/openbao --timeout=300s
for s in datamesh-postgres datamesh-hive-db minio-credentials datamesh-trino; do
 oc -n datamesh wait --for=condition=Ready "externalsecret/$s" --timeout=300s
done
for d in postgres datamesh-hive-metastore-db datamesh-hive-metastore minio trino trino-worker opal-server opal-client; do
 oc -n datamesh rollout status "deployment/$d" --timeout=600s
done
oc -n datamesh get pvc,pods
oc -n datamesh exec deployment/trino -- trino --execute 'SHOW CATALOGS'
echo 'PASS: core rollout and Trino catalog listing'

# Use a unique table to avoid changing existing validation data.
run_sql() { oc -n datamesh exec deployment/trino -- trino --execute "$1"; }
table="iceberg.vp_validation.smoke_$(date +%s)_$$"
run_sql "CREATE SCHEMA IF NOT EXISTS iceberg.vp_validation WITH (location = 's3a://mortgage/vp-validation/')"
run_sql "CREATE TABLE $table (id INTEGER)"
trap 'run_sql "DROP TABLE IF EXISTS $table"' EXIT
run_sql "INSERT INTO $table VALUES (1)"
result=$(run_sql "SELECT count(*) FROM $table WHERE id = 1")
[[ "$result" == '"1"' || "$result" == '1' ]]
run_sql "DROP TABLE $table"
trap - EXIT
echo 'PASS: Iceberg read/write'
for ((i=0;i<30;i++)); do
  if oc -n datamesh exec deployment/opal-client -- python -c '
import json, urllib.request
policies = json.load(urllib.request.urlopen("http://127.0.0.1:8181/v1/policies", timeout=5)).get("result", [])
assert any(p.get("id", "").endswith("data_access.rego") for p in policies), "Expected policy not loaded"
print("Loaded policies:", [p.get("id") for p in policies])
'; then
    echo 'PASS: OPA policy loaded'
    exit 0
  fi
  sleep 5
done
echo 'FAIL: expected OPA policy not loaded' >&2
exit 1
