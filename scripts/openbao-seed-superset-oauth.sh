#!/usr/bin/env bash
set -euo pipefail
set +x
recovery=${1:?Supply recovery JSON path}
read -r -s -p 'Keycloak Superset client secret: ' client_secret; echo
[[ -n "$client_secret" ]]
{ jq -er '.root_token' "$recovery"; printf '%s' "$client_secret" | python3 -c 'import sys,json; print(json.dumps({"client_secret":sys.stdin.read()}))'; } | oc -n openbao exec -i openbao-0 -- sh -ec 'read -r BAO_TOKEN; export BAO_TOKEN BAO_ADDR=http://127.0.0.1:8200; bao kv put -cas=0 secret/datamesh/superset-oauth - >/dev/null'
unset client_secret
echo 'Superset OAuth secret created'
