#!/usr/bin/env bash
set -euo pipefail
set +x
recovery=${1:?Supply recovery JSON path}
read -r -s -p 'Keycloak JupyterHub client secret: ' client_secret
echo
[[ -n "$client_secret" ]]
trap 'unset client_secret' EXIT
# Create only; preserve cookie/proxy keys on subsequent runs.
{
  jq -er '.root_token' "$recovery"
  printf '%s' "$client_secret" | python3 -c 'import sys,json,secrets; print(json.dumps(dict(client_secret=sys.stdin.read(),cookie_secret=secrets.token_hex(32),proxy_token=secrets.token_hex(32))))'
} | oc -n openbao exec -i openbao-0 -- sh -ec '
  read -r BAO_TOKEN
  export BAO_TOKEN BAO_ADDR=http://127.0.0.1:8200
  bao kv put -cas=0 secret/datamesh/jupyterhub - >/dev/null
'
echo 'JupyterHub secrets created'
