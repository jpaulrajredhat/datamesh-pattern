#!/usr/bin/env bash
# Create-only registration for an existing ACM hub. Never adopts unrelated resources.
set -euo pipefail
set +x
umask 077
REPO=$(cd -P "$(dirname "$0")/../.." && pwd)
source "$REPO/scripts/lib/cluster-session.sh"
cd "$REPO"
check=no
case "${1:-}" in --check) check=yes;; --help|-h) echo 'Usage: acm-integration.sh [--check]'; exit 0;; '') ;; *) die 'Unknown argument';; esac
[[ $# -le 1 ]] || die 'Unexpected arguments'
require_tools oc jq helm git
# Read-only preflight also pins and confirms cluster.
pin_cluster
version=$(oc_json get clusterversion version | jq -er '.status.desired.version')
[[ "$version" =~ ^4\.(18|19|20|21|22)\. ]] || die "Unsupported OpenShift version: $version"
oc_json get nodes | jq -e '(.items|length)>0 and all(.items[]; any(.status.conditions[];.type=="Ready" and .status=="True") and any(.status.conditions[];.type=="DiskPressure" and .status=="False"))' >/dev/null || die 'Nodes not ready'
oc_json get storageclass | jq -e '[.items[]|select(.metadata.annotations["storageclass.kubernetes.io/is-default-class"]=="true")]|length==1' >/dev/null || die 'Exactly one default StorageClass required'
while read -r name version; do
  oc_json get crd "$name" | jq -e --arg v "$version" 'any(.status.conditions[];.type=="Established" and .status=="True") and any(.spec.versions[];.name==$v and .served==true)' >/dev/null || die "CRD $name does not serve $version"
done <<'CRDS'
managedclusters.cluster.open-cluster-management.io v1
managedclustersetbindings.cluster.open-cluster-management.io v1beta2
placements.cluster.open-cluster-management.io v1beta1
placementdecisions.cluster.open-cluster-management.io v1beta1
policies.policy.open-cluster-management.io v1
placementbindings.policy.open-cluster-management.io v1
externalsecrets.external-secrets.io v1
secretstores.external-secrets.io v1
applications.argoproj.io v1alpha1
appprojects.argoproj.io v1alpha1
CRDS
oc_json get multiclusterhubs.operator.open-cluster-management.io -A | jq -e '.items|length==1 and .[0].status.phase=="Running"' >/dev/null || die 'Expected one running ACM hub'
oc_json get managedcluster local-cluster | jq -e '.metadata.name=="local-cluster" and .metadata.labels["local-cluster"]=="true" and .metadata.labels.name=="local-cluster" and .metadata.labels["cluster.open-cluster-management.io/clusterset"]=="default" and .metadata.labels["feature.open-cluster-management.io/addon-config-policy-controller"]=="available" and .spec.hubAcceptsClient==true and any(.status.conditions[];.type=="ManagedClusterJoined" and .status=="True") and any(.status.conditions[];.type=="ManagedClusterConditionAvailable" and .status=="True")' >/dev/null || die 'Unready ACM local cluster'
oc_json get managedclusterset default >/dev/null
csvs=$(oc_json get csv -A)
jq -e '[.items[]|select((.metadata.name|startswith("openshift-gitops-operator.")) and .status.phase=="Succeeded")] | length==0 or any(.[];.spec.version|startswith("1.22."))' <<< "$csvs" >/dev/null || die 'GitOps 1.22 required'
if ! jq -e 'any(.items[];(.metadata.name|startswith("openshift-gitops-operator.")) and .status.phase=="Succeeded")' <<< "$csvs" >/dev/null; then log 'Verify GitOps 1.22 separately: no Succeeded CSV'; fi
oc_json -n external-secrets get serviceaccount external-secrets >/dev/null
oc_json -n external-secrets get deployment external-secrets | jq -e '(.status.availableReplicas//0)>0 and any(.status.conditions[];.type=="Available" and .status=="True")' >/dev/null || die 'ESO controller not ready'
argo=$(oc_json get argocd -A | jq -er --arg ns "${VP_DATAMESH_ARGO_NAMESPACE:-}" '[.items[]|select($ns=="" or .metadata.namespace==$ns)] | if length==1 and (.[0].metadata.deletionTimestamp|not) and (.[0].status.phase=="Running" or .[0].status.phase=="Available") then .[0].metadata.namespace else error("Expected one available ArgoCD instance") end')
[[ -z $(git status --porcelain --untracked-files=no) ]] || die 'Commit tracked changes before registering'
remote=${TARGET_ORIGIN:-gitops}
url=$(git remote get-url "$remote")
[[ "$url" =~ ^https://[^/@?\#]+/[^?\#]+$ && "$url" != *@* ]] || die 'Use credential-free HTTPS Git URL'
branch=$(git symbolic-ref --short HEAD)
[[ "${TARGET_BRANCH:-$branch}" == "$branch" ]] || die 'TARGET_BRANCH mismatch'
[[ $(git ls-remote "$remote" "refs/heads/$branch" | awk '{print $1}') == "$(git rev-parse HEAD)" ]] || die 'Publish current branch first'
jq -n --arg repo "$url" --arg rev "$branch" --arg domain "$DOMAIN" --arg cid "$CLUSTER_ID" --arg argo "$argo" '
  def meta($n):{name:$n,namespace:$argo,annotations:{"datamesh.io/installation-mode":"acm-local","datamesh.io/cluster-id":$cid},labels:{"app.kubernetes.io/part-of":"datamesh"}};
  def destination($ns):{server:"https://kubernetes.default.svc",namespace:$ns};
  [{apiVersion:"argoproj.io/v1alpha1",kind:"AppProject",metadata:meta("datamesh-integration"),spec:{description:"Data Mesh local ACM integration (admin-approved repository)",sourceRepos:[$repo],destinations:(["datamesh","keycloak","openbao","datamesh-management",$argo]|unique|map(destination(.))),clusterResourceWhitelist:[{group:"",kind:"Namespace"},{group:"rbac.authorization.k8s.io",kind:"ClusterRoleBinding"}]}},{apiVersion:"argoproj.io/v1alpha1",kind:"Application",metadata:meta("datamesh-acm"),spec:{project:"datamesh-integration",source:{repoURL:$repo,targetRevision:$rev,path:"charts/all/datamesh-acm",helm:{valuesObject:{integration:{repoURL:$repo,revision:$rev,domain:$domain,clusterID:$cid,argoNamespace:$argo,clusterSet:"default"}}}},destination:destination("datamesh-management"),syncPolicy:{automated:{prune:false,selfHeal:true},retry:{limit:20},syncOptions:["CreateNamespace=true"]}}}]' > "$SESSION/acm.json"
project=$(optional_json -n "$argo" get appproject.argoproj.io datamesh-integration)
root=$(optional_json -n "$argo" get application.argoproj.io datamesh-acm)
assert_owned() {
  local actual=$1 index=$2
  [[ -n "$actual" ]] || return 0
  printf '%s' "$actual" | jq -e --slurpfile d "$SESSION/acm.json" --argjson i "$index" '
    def contains_exact($e): . as $a | if ($e|type)=="object" then ($a|type)=="object" and all($e|keys[]; . as $k|($a|has($k)) and ($a[$k]|contains_exact($e[$k]))) else $a==$e end;
    $d[0][$i] as $want | (.metadata.deletionTimestamp|not) and ((.metadata.ownerReferences//[])|length==0) and (.metadata.annotations["argocd.argoproj.io/tracking-id"]|not) and (.metadata.annotations|contains_exact($want.metadata.annotations)) and (.spec|contains_exact($want.spec))' >/dev/null || die 'Refusing adoption of existing resource'
}
assert_owned "$project" 0; assert_owned "$root" 1
if [[ -n "$root" ]]; then [[ -n "$project" ]] || die 'Root exists without project'; log 'Existing owned root; unchanged'; exit 0; fi
for ns in datamesh keycloak openbao datamesh-management; do [[ -z $(optional_json get namespace "$ns") ]] || die "Existing namespace: $ns"; done
oc_json get applications.argoproj.io -A | jq -e '[.items[].metadata.name] | all(.[]; . as $n | ["datamesh-acm","datamesh-region-root","openbao","datamesh-secrets","keycloak-secrets","keycloak-credentials","keycloak","datamesh"]|index($n)|not)' >/dev/null || die 'Existing application names'
if [[ -n $(optional_json get crd patterns.gitops.hybrid-cloud-patterns.io) ]]; then oc_json get pattern -A | jq -e 'all(.items[];.metadata.name!="datamesh")' >/dev/null || die 'Native DataMesh Pattern exists'; fi
jq -e 'all(.items[];.metadata.name| (startswith("rhbk-operator.") or startswith("keycloak-operator."))|not)' <<< "$csvs" >/dev/null || die 'Existing Keycloak operator requires review'
[[ -z $(optional_json get clusterrolebinding openbao-openbao-token-review) ]] || die 'Existing OpenBao RBAC requires review'
for chart in datamesh-acm datamesh-region; do
  ns=$argo; [[ "$chart" != datamesh-acm ]] || ns=datamesh-management
  jq '.[1].spec.source.helm.valuesObject' "$SESSION/acm.json" | helm template "$chart" "charts/all/$chart" -n "$ns" -f - >/dev/null
done
for chart in datamesh keycloak; do helm lint "charts/all/$chart" --namespace "$chart" -f values-global.yaml -f variants/standalone/values-standalone.yaml --set-string "global.localClusterDomain=$DOMAIN"; done
[[ "$check" != yes ]] || { log 'PASS: ACM preflight; no changes'; exit 0; }
for idx in 0 1; do
  [[ "$idx" != 0 || -z "$project" ]] || continue
  jq ".[$idx]" "$SESSION/acm.json" | oc create --dry-run=server -f -
  jq ".[$idx]" "$SESSION/acm.json" | oc create -f -
done
log "Registered $argo/datamesh-acm"
