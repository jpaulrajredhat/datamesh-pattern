#!/usr/bin/env bash
# Read-only fresh-install checks. Deployment belongs to pattern.sh.
set -euo pipefail
cd "$(dirname "$0")/../.."
for cmd in oc jq helm git; do command -v "$cmd" >/dev/null || { echo "Missing dependency: $cmd" >&2; exit 1; }; done
DOMAIN=$(oc get ingress.config.openshift.io cluster -o jsonpath='{.spec.domain}')
[[ -n "$DOMAIN" ]]
echo "Target domain: $DOMAIN"
SC=$(oc get storageclass -o json | jq -er '[.items[] | select(.metadata.annotations["storageclass.kubernetes.io/is-default-class"] == "true") | .metadata.name] | if length == 1 then .[0] else error("Exactly one default storage class required") end')
echo "Default storage: $SC"
oc get nodes
oc get nodes -o json | jq -e '(.items|length)>0 and all(.items[]; any(.status.conditions[]; .type=="Ready" and .status=="True") and any(.status.conditions[]; .type=="DiskPressure" and .status=="False"))' >/dev/null
existing=$(oc get namespace datamesh keycloak openbao --ignore-not-found -o name)
[[ -z "$existing" ]] || { echo "Existing application namespaces detected; complete the intentional uninstall first." >&2; exit 1; }
crd=$(oc get crd patterns.gitops.hybrid-cloud-patterns.io --ignore-not-found -o name)
if [[ -n "$crd" ]]; then
  oc get pattern -A -o json | jq -e 'all(.items[]; .metadata.name!="datamesh")' >/dev/null || { echo 'Existing datamesh Pattern detected' >&2; exit 1; }
fi
[[ -z $(git status --porcelain --untracked-files=no) ]] || { echo 'Commit tracked changes first' >&2; exit 1; }
TARGET_ORIGIN=${TARGET_ORIGIN:-gitops}
url=$(git remote get-url "$TARGET_ORIGIN")
[[ "$url" =~ ^https://[^/@]+/.+ && "$url" != *'@'* ]] || { echo 'Use a credential-free HTTPS remote reachable by Argo CD' >&2; exit 1; }
branch=$(git symbolic-ref --short HEAD)
remote=$(git ls-remote "$TARGET_ORIGIN" "refs/heads/$branch" | cut -f1)
[[ "$remote" == $(git rev-parse HEAD) ]] || { echo 'Push current branch before deployment' >&2; exit 1; }
helm lint charts/all/datamesh -f values-global.yaml -f variants/standalone/values-standalone.yaml --set-string global.localClusterDomain="$DOMAIN"
helm lint charts/all/keycloak --set-string global.localClusterDomain="$DOMAIN"
render=$(mktemp)
trap 'rm -f "$render"' EXIT
helm template datamesh charts/all/datamesh -n datamesh -f values-global.yaml -f variants/standalone/values-standalone.yaml --set-string global.localClusterDomain="$DOMAIN" > "$render"
if grep -Eq 'hive-metastore|hive.metastore.uri|sandbox5169|sandbox3050|gp3-csi' "$render"; then
  echo 'Legacy configuration detected; review rendered manifests' >&2; exit 1
fi
grep -q 'iceberg.catalog.type=rest' "$render"
printf 'Rendered routes:\n'
grep -E '^  host:' "$render" || true
echo 'PASS: read-only fresh-install preflight. Confirm node capacity separately.'
