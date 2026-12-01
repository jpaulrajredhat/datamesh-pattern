#!/usr/bin/env bash
set -euo pipefail
set +x
oc -n keycloak wait externalsecret/datamesh-client-credentials --for=condition=Ready --timeout=180s
oc -n datamesh wait externalsecret/datamesh-trino-oauth2 --for=condition=Ready --timeout=180s
k=$(oc -n keycloak get secret datamesh-client-credentials -o jsonpath='{.data.client-secret}')
d=$(oc -n datamesh get secret datamesh-trino-oauth2 -o jsonpath='{.data.client-secret}')
[[ -n "$k" && "$k" == "$d" ]]
unset k d
echo 'PASS: matching OAuth2 credentials synchronized'
