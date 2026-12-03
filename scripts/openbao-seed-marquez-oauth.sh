#!/usr/bin/env bash
set -euo pipefail
set +x
recovery=${1:?Supply recovery JSON path}
read -r -s -p 'Keycloak Marquez client secret: ' client_secret
echo
[[ -n "$client_secret" ]]
trap 'unset client_secret' EXIT
{
  jq -er '.root_token' "$recovery"
  printf '%s' "$client_secret" | python3 -c 'import sys,json,secrets,base64; print(json.dumps({"client_secret":sys.stdin.read(),"cookie_secret":base64.urlsafe_b64encode(secrets.token_bytes(32)).decode()}))'
} | oc -n openbao exec -i openbao-0 -- sh -ec '
  read -r BAO_TOKEN
  export BAO_TOKEN BAO_ADDR=http://127.0.0.1:8200
  bao kv put -cas=0 secret/datamesh/marquez-oauth - >/dev/null
'
echo 'Marquez OAuth secret created'
