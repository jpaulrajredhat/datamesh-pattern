#!/usr/bin/env bash
set -euo pipefail
set +x
recovery=${1:?Supply recovery JSON path}
bao() {
  jq -er '.root_token' "$recovery" | oc -n openbao exec -i openbao-0 -- sh -ec 'read -r BAO_TOKEN; export BAO_TOKEN BAO_ADDR=http://127.0.0.1:8200; bao "$@"' sh "$@"
}
path=secret/datamesh/jupyter
if bao kv get -format=json "$path" | jq -e '.data.data.token | type == "string" and length >= 32' >/dev/null; then
  echo 'Existing Jupyter token retained'; exit 0
fi
{ jq -er '.root_token' "$recovery"; python3 -c 'import secrets,json; print(json.dumps(dict(token=secrets.token_hex(32))))'; } | oc -n openbao exec -i openbao-0 -- sh -ec 'read -r BAO_TOKEN; export BAO_TOKEN BAO_ADDR=http://127.0.0.1:8200; bao kv put -cas=0 "$1" - >/dev/null' sh "$path"
echo 'Jupyter token created'
