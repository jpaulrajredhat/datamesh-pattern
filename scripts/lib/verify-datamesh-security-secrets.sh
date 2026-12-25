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
for name in datamesh-opal-server datamesh-opal-client; do
  oc -n datamesh wait "externalsecret/$name" --for=condition=Ready --timeout=180s
done
server=$(oc -n datamesh get secret datamesh-opal-server -o json)
client=$(oc -n datamesh get secret datamesh-opal-client -o json)
jq -e '.data | . as $d | all(["private-key","public-key","master-token","webhook-secret"][]; ($d[.]|strings|length)>0)' <<< "$server" >/dev/null
jq -e '.data | keys|sort==["client-token","public-key"]' <<< "$client" >/dev/null
[[ $(jq -er '.data["public-key"]' <<< "$server") == $(jq -er '.data["public-key"]' <<< "$client") ]]
unset server client
echo 'PASS: separate OPAL credentials synchronized'
