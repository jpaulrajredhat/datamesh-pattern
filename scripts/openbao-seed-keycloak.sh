#!/usr/bin/env bash
set -euo pipefail
set +x
file=${1:?Usage: openbao-seed-keycloak.sh /secure/recovery.json}
oc -n openbao wait --for=condition=Ready pod/openbao-0 --timeout=120s
oc -n keycloak wait --for=condition=Ready secretstore/openbao --timeout=120s
# Keep credentials in pipes only. CAS=0 prevents overwriting an existing KV entry.
{
  jq -er '.root_token | strings | select(length>0)' "$file"
  oc -n keycloak get secret keycloak-pgsql-user -o json | jq -ce '
    .data | {user,password,dbname,host,port} |
    if all(.[]; type=="string" and length>0) then map_values(@base64d) else error("missing credential key") end'
} | oc -n openbao exec -i openbao-0 -- sh -ec '
  IFS= read -r BAO_TOKEN
  export BAO_TOKEN BAO_ADDR=http://127.0.0.1:8200
  IFS= read -r payload
  printf "%s" "$payload" | bao kv put -cas=0 -mount=secret keycloak/postgresql - >/dev/null
'
echo 'Seed completed. Existing Kubernetes Secret unchanged.'
