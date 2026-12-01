#!/usr/bin/env bash
set -euo pipefail
set +x
recovery=${1:?Supply recovery JSON path}
bao() {
  jq -er '.root_token' "$recovery" | oc -n openbao exec -i openbao-0 -- sh -ec 'read -r BAO_TOKEN; export BAO_TOKEN BAO_ADDR=http://127.0.0.1:8200; bao "$@"' sh "$@"
}
path=secret/datamesh/superset
if ! payload=$(bao kv get -format=json "$path"); then
  payload=$(python3 -c 'import secrets,json; print(json.dumps({k:secrets.token_hex(32) for k in ("password","secret_key","admin_password")}))')
  { jq -er '.root_token' "$recovery"; printf '%s\n' "$payload"; } | oc -n openbao exec -i openbao-0 -- sh -ec 'read -r BAO_TOKEN; export BAO_TOKEN BAO_ADDR=http://127.0.0.1:8200; bao kv put -cas=0 "$1" - >/dev/null' sh "$path"
fi
bao kv get -format=json "$path" | jq -e '.data.data | [.password,.secret_key,.admin_password] | all(type == "string" and length > 0)' >/dev/null
unset payload
echo 'Superset credentials verified'
