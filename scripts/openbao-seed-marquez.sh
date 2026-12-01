#!/usr/bin/env bash
set -euo pipefail
set +x
recovery=${1:?Supply recovery JSON path}
bao() {
  jq -er '.root_token' "$recovery" | oc -n openbao exec -i openbao-0 -- sh -ec 'read -r BAO_TOKEN; export BAO_TOKEN BAO_ADDR=http://127.0.0.1:8200; bao "$@"' sh "$@"
}
path=secret/datamesh/marquez-db
if bao kv get -format=json "$path" | jq -e '.data.data.password | type == "string" and length > 0' >/dev/null; then
  echo 'Existing Marquez credential retained'; exit 0
fi
payload=$(openssl rand -hex 32 | jq -R '{password:.}')
{ jq -er '.root_token' "$recovery"; printf '%s\n' "$payload"; } | oc -n openbao exec -i openbao-0 -- sh -ec 'read -r BAO_TOKEN; export BAO_TOKEN BAO_ADDR=http://127.0.0.1:8200; bao kv put -cas=0 "$1" - >/dev/null' sh "$path"
unset payload
echo 'Marquez credential created'
