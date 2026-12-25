#!/usr/bin/env bash
# Offline tests: no real oc, no network.
set -euo pipefail
set +x
umask 077
cd "$(dirname "$0")/../.."
REPO=$(pwd -P)
source scripts/lib/cluster-session.sh
source scripts/lib/openbao-secrets.sh
source scripts/lib/provision-opal-auth.sh
source scripts/lib/provision-datamesh-sso.sh
SESSION=$(mktemp -d); trap 'rm -rf "$SESSION"' EXIT
export SESSION
pass() { printf 'PASS %s\n' "$*"; }
for f in scripts/*.sh scripts/lib/*.sh; do bash -n "$f"; done
pass 'shell syntax'
scripts/bootstrap-openbao.sh --help >/dev/null
scripts/configure-datamesh.sh --help >/dev/null
scripts/lib/acm-integration.sh --help >/dev/null
pass 'public help without oc'
CLUSTER_ID=test-cluster
mkdir "$SESSION/recovery"; chmod 700 "$SESSION/recovery"
recovery_path "$SESSION/recovery/recovery.json" yes
printf '%s\n' '{"root_token":"synthetic","unseal_keys_b64":["a","b","c"]}' > "$RECOVERY"
recovery_path "$RECOVERY"
if (CLUSTER_ID=wrong; recovery_path "$RECOVERY" >/dev/null 2>&1); then exit 1; fi
chmod 644 "$RECOVERY"
if (recovery_path "$RECOVERY" >/dev/null 2>&1); then exit 1; fi
chmod 600 "$RECOVERY"
ln -s "$RECOVERY" "$SESSION/recovery/link"
if (recovery_path "$SESSION/recovery/link" >/dev/null 2>&1); then exit 1; fi
pass 'recovery binding, ownership permissions, symlink rejection'
# Native Pattern read-only checks using fake oc functions.
optional_json() { printf '{}'; }
oc_json() { printf '%s' '{"items":[{"metadata":{"name":"datamesh"},"spec":{"variant":"standalone"}}]}'; }
pattern_info | jq -e '.mode=="standalone" and (.apps|index("datamesh"))!=null' >/dev/null
oc_json() { printf '%s' '{"items":[{"metadata":{"name":"datamesh"},"spec":{"variant":"hub"}},{"metadata":{"name":"foreign"},"spec":{}}]}'; }
if pattern_info >/dev/null 2>&1; then exit 1; fi
pass 'native Pattern ownership and overlap refusal'
# Fake KV store (file to retain writes from pipeline subshells).
kv_read() { if [[ -f "$SESSION/kv" ]]; then cat "$SESSION/kv"; else echo '{"data":{},"metadata":{"version":0}}'; fi; }
kv_write() { local p=$1 v=$2; jq -c --argjson v "$v" '{data:.,metadata:{version:($v+1)}}' > "$SESSION/kv"; }
optional_json() { :; }
sync_secret() { printf '%s' "$3" > "$SESSION/synced"; }
printf '%s' '{"password":"example-a","user":"demo"}' | ensure_secret datamesh/test datamesh test user
printf '%s' '{"password":"example-b","user":"demo"}' | ensure_secret datamesh/test datamesh test user
jq -e '.data.password=="example-a" and .metadata.version==1' "$SESSION/kv" >/dev/null
if (printf '%s' '{"password":"example-b","user":"changed"}' | ensure_secret datamesh/test datamesh test user) >/dev/null 2>&1; then exit 1; fi
optional_json() { echo '{"data":{"password":"d3Jvbmc=","user":"ZGVtbw=="}}'; }
if (printf '%s' '{"password":"example-b","user":"demo"}' | ensure_secret datamesh/test datamesh test user) >/dev/null 2>&1; then exit 1; fi
rm "$SESSION/kv"
if (printf '%s' '{"password":"example-a","user":"demo"}' | ensure_secret datamesh/test datamesh test user) >/dev/null 2>&1; then exit 1; fi
pass 'KV CAS create, reuse, fixed-key and Kubernetes drift/migration refusal'
matches_secret '{"test":"value"}' '{"data":{"test":"dmFsdWU="}}'
if matches_secret '{"test":"other"}' '{"data":{"test":"dmFsdWU="}}'; then exit 1; fi
pass 'ESO value comparison'
merge_credential test '{"client_secret":"first","cookie_secret":"cookie1"}' '{"data":{},"metadata":{"version":0}}'
old=$(kv_read test)
merge_credential test '{"client_secret":"first","cookie_secret":"cookie2","proxy_token":"new"}' "$old"
jq -e '.data.cookie_secret=="cookie1" and .data.proxy_token=="new" and .metadata.version==2' "$SESSION/kv" >/dev/null
if (merge_credential test '{"client_secret":"changed"}' "$(kv_read test)") >/dev/null 2>&1; then exit 1; fi
pass 'SSO CAS merge, existing cookies preserved and client mismatch refusal'
b64=$(random_b64)
[[ $(printf '%s' "$b64" | tr '_-' '/+' | openssl base64 -d -A | wc -c | tr -d ' ') == 32 ]]
claims=$(printf '{"exp":1900000000}' | openssl base64 -A | tr '/+' '_-' | tr -d '=')
[[ $(opal_token_claims "header.$claims.signature") == 1900000000 ]]
if opal_token_claims 'invalid' >/dev/null 2>&1; then exit 1; fi
pass 'base64 key and JWT expiration extraction'
# OPAL documented PEM encoding round trip.
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$SESSION/pem" 2>/dev/null
openssl pkey -in "$SESSION/pem" -pubout > "$SESSION/pub"
tr '\n' '_' < "$SESSION/pem" | tr '_' '\n' > "$SESSION/decoded"
cmp "$SESSION/pem" "$SESSION/decoded"
[[ $(openssl pkey -in "$SESSION/decoded" -pubout) == $(cat "$SESSION/pub") ]]
pass 'OPAL RSA PEM encoding/keypair'
# Static Helm safety assertions; real rendering is required on target.
grep -q 'OPAL_AUTH_PUBLIC_KEY_FORMAT' charts/all/datamesh/charts/opal/templates/{server,client}.yaml
! grep -q 'OPAL_AUTH_PRIVATE_KEY\|master-token\|webhook-secret' charts/all/datamesh/charts/opal/templates/client.yaml
grep -q 'OPAL_POLICY_REPO_WEBHOOK_SECRET' charts/all/datamesh/charts/opal/templates/server.yaml
grep -q 'datamesh/opal-client' charts/all/datamesh/charts/opal/templates/external-secret.yaml
grep -q '@sha256:' charts/all/datamesh/charts/opal/values.yaml
pass 'OPAL manifest secret separation and image pinning (static)'
grep -q 'opal-server@sha256:' charts/all/datamesh/values.yaml
grep -q 'opal-client@sha256:' charts/all/datamesh/values.yaml
pass 'parent Helm image overrides pinned'
source scripts/lib/keycloak-admin.sh
SSO=https://sso.example.invalid
KC_USER=demo
KC_PASSWORD=synthetic-password
KC_TOKEN=old-token
kc_curl() {
  local output='' url='' method='' header='' arg
  while (( $# )); do
    arg=$1; shift
    case "$arg" in
      -o) output=$1; shift;;
      -X) method=$1; shift;;
      -H) header=$1; shift;;
      -w|--data-binary) shift;;
      https://*) url=$arg;;
    esac
    [[ "$arg" != *synthetic-password* && "$arg" != *new-token* ]] || return 1
  done
  case "$url" in
    */token) cat >/dev/null; printf '{"access_token":"new-token"}' > "$output"; printf 200;;
    */missing) : > "$output"; printf 404;;
    *) if grep -q new-token "$SESSION/kc.header"; then printf '{"enabled":true}' > "$output"; printf 200
       else : > "$output"; printf 401; fi;;
  esac
}
kc_request GET /test | jq -e '.enabled==true' >/dev/null
[[ $(kc_request GET /missing '' yes) == null ]]
pass 'Keycloak simulated HTTP 401 refresh and optional 404'
