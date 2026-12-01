#!/usr/bin/env bash
set -euo pipefail
set +x
oc -n keycloak wait --for=condition=Ready secretstore/openbao --timeout=120s
oc -n keycloak wait --for=condition=Ready externalsecret/keycloak-pgsql-user --timeout=180s
oc -n keycloak get secret keycloak-pgsql-user -o json | jq -e '.data | [.user,.password,.dbname,.host,.port] | all(.[]; type=="string" and length>0)' >/dev/null
oc -n keycloak wait --for=condition=Ready keycloak/keycloak --timeout=180s
oc -n keycloak rollout status deployment/keycloak-pgsql --timeout=180s
oc -n keycloak get pvc keycloak-pgsql-data -o json | jq -e '.status.phase=="Bound"' >/dev/null
oc -n keycloak get csv rhbk-operator.v26.4.18-opr.2 -o json | jq -e '.status.phase=="Succeeded"' >/dev/null
echo 'PASS: Keycloak credential synchronization and workload readiness'
