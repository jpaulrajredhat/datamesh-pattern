#!/usr/bin/env bash

set -euo pipefail
set +x

recovery=${1:?Supply recovery JSON path}

read -r -s -p 'Keycloak Superset client secret: ' client_secret
echo

[[ -n "$client_secret" ]]
trap 'unset client_secret' EXIT

{
    jq -er '.root_token' "$recovery"

    printf '%s' "$client_secret" | \
        python3 -c 'import sys,json; print(json.dumps({"client_secret":sys.stdin.read()}))'

} | oc -n openbao exec -i openbao-0 -- sh -ec '
    read -r BAO_TOKEN

    export BAO_TOKEN
    export BAO_ADDR=http://127.0.0.1:8200

    bao kv put secret/datamesh/superset-oauth - >/dev/null
'

echo "Superset OAuth secret saved successfully"