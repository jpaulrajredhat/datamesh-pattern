#!/usr/bin/env bash
set -euo pipefail
set +x
recovery=${1:?Supply recovery JSON path}
read -rs -p 'New group-sync client secret (reuse for Keycloak): ' secret; echo
[[ -n "$secret" ]]
{ jq -er '.root_token' "$recovery"; printf '%s' "$secret" | python3 -c 'import json,sys; print(json.dumps({"client-secret":sys.stdin.read()}))'; } | oc -n openbao exec -i openbao-0 -- sh -ec 'read -r BAO_TOKEN; export BAO_TOKEN BAO_ADDR=http://127.0.0.1:8200; bao kv put -cas=0 secret/datamesh/trino-group-sync - >/dev/null'
unset secret
