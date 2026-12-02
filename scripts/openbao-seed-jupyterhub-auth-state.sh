#!/usr/bin/env bash
set -euo pipefail
set +x
recovery=${1:?Supply recovery JSON path}
{ jq -er '.root_token' "$recovery"; python3 -c 'import json,secrets; print(json.dumps({"crypt_key":secrets.token_hex(32)}))'; } | oc -n openbao exec -i openbao-0 -- sh -ec 'read -r BAO_TOKEN; export BAO_TOKEN BAO_ADDR=http://127.0.0.1:8200; bao kv put -cas=0 secret/datamesh/jupyterhub-auth-state - >/dev/null'
