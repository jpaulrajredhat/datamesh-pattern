#!/usr/bin/env bash
# Authenticated, disposable Iceberg and PostgreSQL smoke test from the workstation.
set -euo pipefail
set +x
user_id=${1:?Usage: verify-datamesh-core.sh KEYCLOAK_USER_UUID (mesh-admin)}
[[ "$user_id" =~ ^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$ ]] || { echo 'Supply the actual Keycloak UUID, not the username.' >&2; exit 1; }
command -v trino >/dev/null
domain=$(oc get ingress.config.openshift.io cluster -o jsonpath='{.spec.domain}')
host=$(oc -n datamesh get route trino -o jsonpath='{.spec.host}')
[[ "$host" == "trino.$domain" ]]
printf 'Authenticate in the browser as mesh-admin for %s.\n' "$host"
run_sql() {
  trino --server "https://$host" --external-authentication --user "$user_id" --output-format CSV --execute "$1"
}
table="iceberg.validation.smoke_$(date +%s)_$$"
# Do not remove a table we did not successfully create.
created=false
cleanup() {
  if [[ "$created" == true ]]; then
    run_sql "DROP TABLE $table" || echo "Manual cleanup required: $table" >&2
  fi
}
trap cleanup EXIT
[[ $(run_sql 'SELECT current_user') == "\"$user_id\"" ]]
echo 'PASS: effective authenticated UUID'
run_sql 'SHOW SCHEMAS FROM postgres'
run_sql 'SHOW SCHEMAS FROM iceberg'
run_sql "CREATE SCHEMA IF NOT EXISTS iceberg.validation WITH (location='s3://warehouse/validation')"
run_sql "CREATE TABLE $table (id BIGINT, amount BIGINT) WITH (format='PARQUET',format_version=2)"
created=true
run_sql "INSERT INTO $table VALUES (1,100),(2,200),(3,300)"
result=$(run_sql "SELECT count(*),sum(amount) FROM $table")
[[ "$result" == '"3","600"' || "$result" == '3,600' ]]
run_sql "DROP TABLE $table"
created=false
echo 'PASS: authenticated Iceberg REST write/read, 3 rows, sum 600, test table removed'
