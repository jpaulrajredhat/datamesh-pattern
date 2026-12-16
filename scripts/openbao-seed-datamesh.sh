#!/usr/bin/env bash
set -euo pipefail
set +x
# Fresh installation only; CAS=0 prevents overwriting existing values.
recovery=${1:?Supply recovery JSON path}
for s in datamesh-postgres datamesh-iceberg-db minio-credentials datamesh-trino; do
  if oc -n datamesh get secret "$s" >/dev/null 2>&1; then echo "Existing secret $s; stop and migrate instead" >&2; exit 1; fi
done
seed() {
  local path=$1 payload=$2
  { jq -er '.root_token' "$recovery"; printf '%s\n' "$payload"; } | oc -n openbao exec -i openbao-0 -- sh -ec 'read -r BAO_TOKEN; export BAO_TOKEN BAO_ADDR=http://127.0.0.1:8200; bao kv put -cas=0 "secret/datamesh/$1" - >/dev/null' sh "$path"
  echo "Seeded $path"
}
random() { openssl rand -hex 32; }
seed postgres "$(jq -nc --arg p "$(random)" --arg a "$(random)" '{user:"airflow",dbname:"airflow",password:$p,admin:$a}')"
seed iceberg-db "$(jq -nc --arg p "$(random)" --arg a "$(random)" '{user:"iceberg",dbname:"iceberg_catalog",password:$p,admin:$a}')"
seed minio "$(jq -nc --arg p "$(random)" '{AWS_ACCESS_KEY_ID:"datameshadmin",AWS_SECRET_ACCESS_KEY:$p,S3_URL:"http://minio:9000"}')"
seed trino "$(jq -nc --arg p "$(random)" '{TRINO_SHARED_SECRET:$p}')"
