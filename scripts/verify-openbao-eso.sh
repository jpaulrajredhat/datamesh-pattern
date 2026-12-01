#!/usr/bin/env bash
set -euo pipefail
for crd in secretstores externalsecrets; do
  oc wait --for=condition=Established "crd/$crd.external-secrets.io" --timeout=300s
  oc get "crd/$crd.external-secrets.io" -o json | jq -e '.spec.versions | any(.name == "v1" and .served)' >/dev/null || { echo "ESO v1 API unavailable: $crd" >&2; exit 1; }
done
for ns in datamesh keycloak; do
  for ((i=0;i<60;i++)); do
    if oc -n "$ns" get secretstore openbao >/dev/null 2>&1 && oc -n "$ns" get externalsecret openbao-smoke-test >/dev/null 2>&1; then break; fi
    sleep 5
  done
  oc -n "$ns" wait --for=condition=Ready secretstore/openbao --timeout=300s
  oc -n "$ns" wait --for=condition=Ready externalsecret/openbao-smoke-test --timeout=300s
  oc -n "$ns" get secret openbao-smoke-test -o json | jq -e '.data.status == "b2s="' >/dev/null
  echo "$ns: OpenBao ESO synchronization passed"
done
