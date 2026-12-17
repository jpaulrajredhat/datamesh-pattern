#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
for cmd in oc jq helm git; do command -v "$cmd" >/dev/null; done
DOMAIN=$(oc get ingress.config.openshift.io cluster -o jsonpath='{.spec.domain}')
[[ -n "$DOMAIN" ]] || exit 1
SC=$(oc get storageclass -o json | jq -er '[.items[] | select(.metadata.annotations["storageclass.kubernetes.io/is-default-class"] == "true") | .metadata.name] | if length == 1 then .[0] else error("Exactly one default storage class required") end')
printf 'Cluster domain: %s\nDefault storage: %s\n' "$DOMAIN" "$SC"
oc get nodes
helm lint charts/all/datamesh -f values-global.yaml -f variants/standalone/values-standalone.yaml --set-string global.localClusterDomain="$DOMAIN"
helm lint charts/all/keycloak --set-string global.localClusterDomain="$DOMAIN"
render=$(mktemp); trap 'rm -f "$render"' EXIT
helm template datamesh charts/all/datamesh -n datamesh -f values-global.yaml -f variants/standalone/values-standalone.yaml --set-string global.localClusterDomain="$DOMAIN" > "$render"
if grep -Eq 'sandbox5169|sandbox3050|gp3-csi' "$render"; then echo 'Old cluster configuration detected' >&2; exit 1; fi
printf 'Rendered routes:\n'; grep -E '^  host:' "$render" || true
if [[ ${1:-} != --bootstrap ]]; then echo 'Preflight only. Commit and push patch before running --bootstrap.'; exit 0; fi
[[ -z $(git status --porcelain --untracked-files=no) ]] || { echo 'Commit tracked changes first' >&2; exit 1; }
if [[ -z ${TARGET_ORIGIN:-} ]]; then
  if git remote get-url gitops >/dev/null 2>&1; then TARGET_ORIGIN=gitops; else TARGET_ORIGIN=origin; fi
fi
export TARGET_ORIGIN
repo_url=$(git config --get "remote.$TARGET_ORIGIN.url")
[[ "$repo_url" =~ ^https://[^/@]+/.+ && "$repo_url" != *'@'* ]] || {
  echo 'Use a credential-free HTTPS remote reachable by Argo CD (for example TARGET_ORIGIN=gitops).' >&2
  exit 1
}
branch=$(git symbolic-ref --short HEAD)
remote=$(git ls-remote "$TARGET_ORIGIN" "refs/heads/$branch" | cut -f1)
[[ "$remote" == $(git rev-parse HEAD) ]] || { echo 'Push current branch first' >&2; exit 1; }
./pattern.sh make validate-prereq
./pattern.sh make validate-schema
./pattern.sh make validate-cluster
./pattern.sh make operator-deploy
echo 'Pattern bootstrap submitted. OpenBao initialization and Keycloak provisioning remain separate steps.'
