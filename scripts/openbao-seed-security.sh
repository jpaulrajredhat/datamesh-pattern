#!/usr/bin/env bash
set -euo pipefail
set +x
recovery=${1:?Supply recovery JSON path}
# Read existing value on retry; create only if metadata is absent (CAS protects races).
bao() {
  jq -er '.root_token' "$recovery" | oc -n openbao exec -i openbao-0 -- sh -ec 'read -r BAO_TOKEN; export BAO_TOKEN BAO_ADDR=http://127.0.0.1:8200; bao "$@"' sh "$@"
}
# Avoid passing generated secrets as command arguments.
put() {
  { jq -er '.root_token' "$recovery"; printf '%s\n' "$payload"; } | oc -n openbao exec -i openbao-0 -- sh -ec 'read -r BAO_TOKEN; export BAO_TOKEN BAO_ADDR=http://127.0.0.1:8200; bao kv put -cas=0 "$1" - >/dev/null' sh "$1"
}
source_path=secret/keycloak/datamesh-clients
target_path=secret/datamesh/trino-oauth2
if ! payload=$(bao kv get -format=json "$source_path" | jq -ce '.data.data | select(."client-secret" | type == "string" and length > 0)'); then
  payload=$(openssl rand -hex 32 | jq -Rnc '[inputs][0] | {"client-secret":.}')
  put "$source_path"
fi
if existing=$(bao kv get -format=json "$target_path" | jq -ce '.data.data'); then
  [[ $(jq -r '."client-secret"' <<< "$existing") == $(jq -r '."client-secret"' <<< "$payload") ]] || { echo 'Credential mismatch; stop without rotation' >&2; exit 1; }
else
  put "$target_path"
fi
unset payload existing
printf 'Security credential paths ready\n'
