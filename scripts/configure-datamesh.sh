#!/usr/bin/env bash
set -euo pipefail
set +x
umask 077
REPO=$(cd -P "$(dirname "$0")/.." && pwd)
source "$REPO/scripts/lib/cluster-session.sh"
case "${1:-}" in --help|-h|'') echo 'Usage: configure-datamesh.sh /absolute/private/recovery.json [--ca-file CA.pem] [--demo-users] [--opal-only]'; [[ $# != 0 ]]; exit $?;; esac
path=$1; shift
CA_FILE=''; DEMO=no; OPAL_ONLY=no
while (( $# )); do
  case "$1" in
    --ca-file) [[ $# -ge 2 && -r "$2" ]] || die 'CA file required'; CA_FILE=$(cd -P "$(dirname "$2")" && pwd)/$(basename "$2"); shift 2;;
    --demo-users) DEMO=yes; shift;;
    --opal-only) OPAL_ONLY=yes; shift;;
    *) die "Unknown option: $1";;
  esac
done
require_tools openssl curl jq oc
pin_cluster
require_pattern
recovery_path "$path"
require_unsealed
for lib in openbao-secrets configure-applications keycloak-admin provision-datamesh-realm provision-datamesh-sso provision-datamesh-users provision-opal-auth; do source "$REPO/scripts/lib/$lib.sh"; done
cd "$REPO"
if [[ "$OPAL_ONLY" == yes ]]; then
  [[ "$DEMO" == no ]] || die 'Cannot combine --opal-only and --demo-users'
  provision_opal
  exit 0
fi
for crd in keycloaks.k8s.keycloak.org externalsecrets.external-secrets.io secretstores.external-secrets.io; do
  wait_resource '' "crd/$crd"
  oc wait --for=condition=Established "crd/$crd" --timeout=120s
done
for res in secretstore/openbao externalsecret/keycloak-pgsql-user keycloak/keycloak deployment/keycloak-pgsql route/keycloak; do wait_resource keycloak "$res"; done
bootstrap_keycloak
configure_base
provision_opal
bash scripts/lib/verify-datamesh-security-secrets.sh
host=$(admitted_route keycloak keycloak)
[[ "$host" == "sso.$DOMAIN" ]] || die 'Keycloak route differs from issuer'
SSO="https://$host"; KC_REALM=/admin/realms/data-product-hub
end=$((SECONDS+300))
until kc_curl --fail "$SSO/realms/master/.well-known/openid-configuration" | jq -e --arg issuer "$SSO/realms/master" '.issuer==$issuer' >/dev/null; do
  (( SECONDS < end )) || die 'Keycloak HTTPS discovery unavailable'
  sleep 5
done
read -r -p 'Keycloak master admin username [temp-admin]: ' KC_USER </dev/tty
KC_USER=${KC_USER:-temp-admin}
read -rs -p 'Keycloak master admin password: ' KC_PASSWORD </dev/tty; log ''
KC_TOKEN=''
kc_refresh
provision_realm
oc -n datamesh rollout status deployment/minio --timeout=600s
bash scripts/lib/configure-minio-mlflow.sh "$RECOVERY"
provision_sso
if [[ "$DEMO" == yes ]]; then provision_demo_users; fi
unset KC_PASSWORD KC_TOKEN
log 'PASS: application configuration complete; run scripts/validate-pattern.sh'
