#!/usr/bin/env bash
set -euo pipefail
set +x
recovery=${1:?Supply recovery JSON path}
bao() {
  jq -er '.root_token' "$recovery" | oc -n openbao exec -i openbao-0 -- sh -ec 'read -r BAO_TOKEN; export BAO_TOKEN BAO_ADDR=http://127.0.0.1:8200; bao "$@"' sh "$@"
}
path=secret/datamesh/airflow
if bao kv get -format=json "$path" | jq -e '.data.data | [.password,.fernet,.web_secret,.admin_password] | all(type == "string" and length > 0)' >/dev/null; then
  echo 'Existing Airflow credentials retained'; exit 0
fi
payload=$(python3 -c 'import secrets,base64,json; print(json.dumps(dict(password=secrets.token_hex(32),fernet=base64.urlsafe_b64encode(secrets.token_bytes(32)).decode(),web_secret=secrets.token_hex(32),admin_password=secrets.token_hex(24))))')
{ jq -er '.root_token' "$recovery"; printf '%s\n' "$payload"; } | oc -n openbao exec -i openbao-0 -- sh -ec 'read -r BAO_TOKEN; export BAO_TOKEN BAO_ADDR=http://127.0.0.1:8200; bao kv put -cas=0 "$1" - >/dev/null' sh "$path"
unset payload
echo 'Airflow credentials created'
