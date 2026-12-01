#!/usr/bin/env bash
set -euo pipefail

WAIT_TIMEOUT=${WAIT_TIMEOUT:-120s}
REQUEST_TIMEOUT=${REQUEST_TIMEOUT:-10s}
failed=0
k() { oc --request-timeout="$REQUEST_TIMEOUT" "$@"; }
wait_ready() { oc --request-timeout="$WAIT_TIMEOUT" wait --for=condition=Ready "$@" --timeout="$WAIT_TIMEOUT"; }
for cmd in oc jq; do
  command -v "$cmd" >/dev/null || { echo "Missing dependency: $cmd" >&2; exit 1; }
done

echo '=== OpenShift API ==='
k get --raw=/readyz >/dev/null || { echo 'FAIL: API unavailable or readiness check denied' >&2; exit 1; }

echo '=== OpenBao ==='
if ! k exec -n openbao openbao-0 -- env BAO_ADDR=http://127.0.0.1:8200 BAO_CLIENT_TIMEOUT=5s bao status -format=json | jq -e '.initialized == true and .sealed == false' >/dev/null; then
  echo 'FAIL: OpenBao is unavailable, uninitialized or sealed' >&2
  k get pods,pvc -n openbao || true
  exit 1
fi

echo '=== ESO controller ==='
if ! oc --request-timeout="$WAIT_TIMEOUT" rollout status deployment/external-secrets -n external-secrets --timeout="$WAIT_TIMEOUT"; then
  k get pods -n external-secrets || true
  exit 1
fi
for crd in secretstores externalsecrets; do
  if ! oc --request-timeout="$WAIT_TIMEOUT" wait --for=condition=Established "crd/$crd.external-secrets.io" --timeout="$WAIT_TIMEOUT" || ! k get "crd/$crd.external-secrets.io" -o json | jq -e '.spec.versions | any(.name == "v1" and .served)' >/dev/null; then
    echo "FAIL: ESO v1 API unavailable: $crd" >&2
    exit 1
  fi
done

for ns in datamesh keycloak; do
  echo "=== $ns ==="
  if ! k auth can-i create serviceaccounts/openbao-reader --subresource=token -n "$ns" --as=system:serviceaccount:external-secrets:external-secrets; then
    echo "FAIL: $ns TokenRequest permission check (requires impersonation rights)" >&2
    failed=1
  fi
  if wait_ready secretstore/openbao -n "$ns" && wait_ready externalsecret/openbao-smoke-test -n "$ns" && k get secret openbao-smoke-test -n "$ns" -o json | jq -e '.data.status == "b2s="' >/dev/null; then
    echo "PASS: $ns OpenBao ESO synchronization"
  else
    echo "FAIL: $ns OpenBao ESO synchronization" >&2
    for resource in secretstore/openbao externalsecret/openbao-smoke-test; do
      k get "$resource" -n "$ns" -o json | jq '{name:.metadata.name, conditions:[.status.conditions[]? | {type,status,reason}]}' || true
    done
    failed=1
  fi
done
if (( failed )); then
  echo 'Verification failed in one or more checks' >&2
  exit 1
fi
echo 'PASS: All OpenBao ESO checks completed'
