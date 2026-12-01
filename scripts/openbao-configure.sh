#!/usr/bin/env bash
set -euo pipefail
set +x
ns=${OPENBAO_NAMESPACE:-openbao}
file=${1:?Usage: openbao-configure.sh /secure/path/recovery.json}
jq -e '.root_token | strings | length > 0' "$file" >/dev/null
oc -n "$ns" wait --for=condition=Ready pod/openbao-0 --timeout=120s
for ((i=0;i<60;i++)); do
  if [[ $(oc auth can-i create tokenreviews.authentication.k8s.io --as="system:serviceaccount:$ns:openbao" 2>/dev/null) == yes ]]; then break; fi
  sleep 5
done
[[ $(oc auth can-i create tokenreviews.authentication.k8s.io --as="system:serviceaccount:$ns:openbao" 2>/dev/null) == yes ]] || { echo 'TokenReview RBAC missing or impersonation unavailable' >&2; exit 1; }
jq -er '.root_token' "$file" | oc -n "$ns" exec -i openbao-0 -- sh -ec '
  IFS= read -r BAO_TOKEN
  export BAO_TOKEN BAO_ADDR=http://127.0.0.1:8200
  # Use CLI detailed listings to validate existing mounts without requiring jq in the server image.
  if ! bao secrets list | grep -q "^secret/ "; then
    bao secrets enable -path=secret kv-v2
  fi
  bao read -format=json sys/mounts/secret/tune | grep -Eq '"version"[[:space:]]*:[[:space:]]*"2"' || { echo "Existing secret mount is not confirmed KV v2" >&2; exit 1; }
  if ! bao auth list | grep -q "^kubernetes/ "; then
    bao auth enable -path=kubernetes kubernetes
  fi
  bao auth list | grep -Eq "^kubernetes/[[:space:]]+kubernetes[[:space:]]" || exit 1
  bao write auth/kubernetes/config kubernetes_host=https://kubernetes.default.svc:443 disable_local_ca_jwt=false
  printf "%s\n" '\''path "secret/data/datamesh/*" { capabilities = ["read"] }'\'' | bao policy write datamesh-read -
  printf "%s\n" '\''path "secret/data/keycloak/*" { capabilities = ["read"] }'\'' | bao policy write keycloak-read -
  bao secrets list
  bao auth list
  bao policy list
'
