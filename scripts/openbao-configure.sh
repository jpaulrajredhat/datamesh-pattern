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
  mounts=$(bao secrets list)
  if ! printf "%s\n" "$mounts" | grep -Eq "^secret/[[:space:]]"; then
    bao secrets enable -path=secret kv-v2 >&2
  fi
  bao secrets list -format=json
' | jq -e ' .["secret/"].type == "kv" and (.["secret/"].options.version | tostring) == "2" ' >/dev/null || { echo "Existing secret mount is not confirmed KV v2" >&2; exit 1; }
jq -er '.root_token' "$file" | oc -n "$ns" exec -i openbao-0 -- sh -ec '
  IFS= read -r BAO_TOKEN
  export BAO_TOKEN BAO_ADDR=http://127.0.0.1:8200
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
# Dedicated short-lived ESO roles, restricted to their own namespaces.
jq -er '.root_token' "$file" | oc -n "$ns" exec -i openbao-0 -- sh -ec '
  IFS= read -r BAO_TOKEN
  export BAO_TOKEN BAO_ADDR=http://127.0.0.1:8200
  for domain in datamesh keycloak; do
    bao write "auth/kubernetes/role/$domain-eso" \
      bound_service_account_names=openbao-reader \
      bound_service_account_namespaces="$domain" \
      audience=openbao token_policies="$domain-read" \
      token_ttl=15m token_max_ttl=30m
    # Non-sensitive, dedicated test path only; never overwrite application credentials.
    bao kv put -mount=secret "$domain/smoke-test" status=ok
  done
'
