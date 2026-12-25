# Source only from the public entry points (Bash 3.2+).
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
log() { printf '%s\n' "$*" >&2; }
require_tools() { local c; for c in "$@"; do command -v "$c" >/dev/null || die "Missing dependency: $c"; done; }
oc_json() { oc --request-timeout=20s "$@" -o json; }
optional_json() { oc --request-timeout=20s "$@" --ignore-not-found -o json; }
pin_cluster() {
  require_tools oc jq mktemp
  local context confirmed
  context=$(oc config current-context) || die 'No active context'
  [[ -n "$context" ]] || die 'No active context'
  SESSION=$(mktemp -d "${TMPDIR:-/tmp}/datamesh.XXXXXXXX") || die 'Cannot create session'
  trap 'rm -rf -- "$SESSION"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  (umask 077; oc --context "$context" config view --raw --flatten --minify > "$SESSION/config")
  export KUBECONFIG="$SESSION/config"
  DOMAIN=$(oc_json get ingress.config.openshift.io cluster | jq -er '.spec.domain | select(test("^[A-Za-z0-9.-]+$"))')
  CLUSTER_ID=$(oc_json get clusterversion version | jq -er '.spec.clusterID | strings | select(length>0)')
  log "Context: $context; cluster domain: $DOMAIN"
  read -r -p 'Type cluster domain to confirm: ' confirmed
  [[ "$confirmed" == "$DOMAIN" ]] || die 'Cancelled'
}
# Output only non-secret Argo application identities; used by validation as well.
pattern_info() {
  local crd patterns apps cid namespace source
  crd=$(optional_json get crd patterns.gitops.hybrid-cloud-patterns.io) || return 1
  if [[ -n "$crd" ]]; then
    patterns=$(oc_json get pattern -A) || return 1
    if jq -e 'any(.items[];.metadata.name=="datamesh")' <<< "$patterns" >/dev/null; then
      jq -e '
        .items | if length==1 and .[0].metadata.name=="datamesh" and (.[0].metadata.deletionTimestamp|not) and (.[0].spec.variant=="standalone" or .[0].spec.variant=="hub")
        then .[0].spec.variant as $v | {mode:$v,namespace:"vp-gitops",apps:(["datamesh-"+$v,"datamesh","datamesh-secrets","keycloak","keycloak-credentials","keycloak-secrets","openbao","openshift-external-secrets"] + (if $v=="hub" then ["acm"] else [] end))}
        else error("Unexpected Pattern ownership") end' <<< "$patterns"
      return
    fi
  fi
  apps=$(oc_json get applications.argoproj.io -A) || return 1
  cid=$(oc_json get clusterversion version | jq -er '.spec.clusterID') || return 1
  namespace=$(jq -er '[.items[]|select(.metadata.name=="datamesh-acm")] | if length==1 then .[0].metadata.namespace else error("No unique ACM root") end' <<< "$apps") || return 1
  jq -e --arg cid "$cid" --arg ns "$namespace" '
    def own($a;$p): $a.metadata.namespace==$ns and ($a.metadata.deletionTimestamp|not) and $a.metadata.annotations["datamesh.io/installation-mode"]=="acm-local" and $a.metadata.annotations["datamesh.io/cluster-id"]==$cid and $a.spec.project=="datamesh-integration" and $a.spec.source.path==("charts/all/"+$p) and $a.spec.destination.server=="https://kubernetes.default.svc";
    def one($n): [.items[]|select(.metadata.name==$n)] | if length==1 then .[0] else error("Missing/ambiguous application: "+$n) end;
    . as $all | one("datamesh-acm") as $r |
    one("datamesh-region-root") as $region |
    def same($a): $a.spec.source.repoURL==$r.spec.source.repoURL and $a.spec.source.targetRevision==$r.spec.source.targetRevision;
    own($r;"datamesh-acm") and own($region;"datamesh-region") and same($region) and
    all([["openbao","openbao","openbao"],["datamesh-secrets","openbao-config","datamesh"],["keycloak-secrets","openbao-config","keycloak"],["keycloak-credentials","keycloak-credentials","keycloak"],["keycloak","keycloak","keycloak"],["datamesh","datamesh","datamesh"]][]; . as $x | ($all|one($x[0])) as $a | own($a;$x[1]) and same($a) and $a.spec.destination.namespace==$x[2])' <<< "$apps" >/dev/null || return 1
  oc_json get placementdecisions -n datamesh-management -l cluster.open-cluster-management.io/placement=datamesh-local | jq -e '[.items[].status.decisions[]?.clusterName]|unique==["local-cluster"]' >/dev/null || return 1
  local n
  for n in openbao keycloak datamesh; do
    oc_json get namespace "$n" | jq -e --arg id "$cid" '.metadata.annotations | .["datamesh.io/cluster-id"]==$id and .["datamesh.io/installation-mode"]=="acm-local"' >/dev/null || return 1
  done
  jq -n --arg ns "$namespace" '{mode:"acm-local",namespace:$ns,apps:["datamesh-acm","datamesh-region-root","datamesh","datamesh-secrets","keycloak","keycloak-credentials","keycloak-secrets","openbao"]}'
}
require_pattern() { pattern_info >/dev/null || die 'Unverified DataMesh installation ownership'; }
private_mode() {
  local path=$1 mode owner
  [[ ! -L "$path" ]] || return 1
  if stat -c '%a %u' "$path" >/dev/null 2>&1; then
    read -r mode owner <<< "$(stat -c '%a %u' "$path")"
  else read -r mode owner <<< "$(stat -f '%Lp %u' "$path")"; fi
  [[ "$owner" == "$(id -u)" && "$mode" =~ ^[0-7]+$ ]] && (( (8#$mode & 077) == 0 ))
}
recovery_path() {
  local raw=$1 create=${2:-no} parent binding
  [[ "$raw" == /* && ! -L "$raw" ]] || die 'Use an absolute non-symlink recovery path'
  parent=$(cd -P "$(dirname "$raw")" && pwd) || die 'Recovery directory must exist'
  private_mode "$parent" || die 'Recovery directory must be private and owned by you'
  RECOVERY="$parent/$(basename "$raw")"
  case "$RECOVERY" in "$REPO"/*) die 'Recovery must be outside Git';; esac
  binding="$RECOVERY.cluster-id"
  if [[ -e "$binding" || -L "$binding" ]]; then
    [[ -f "$binding" ]] && private_mode "$binding" || die 'Unsafe cluster binding'
    [[ $(cat "$binding") == "$CLUSTER_ID" ]] || die 'Recovery belongs to another cluster'
  else
    [[ ! -e "$RECOVERY" && "$create" == yes ]] || die 'Missing cluster binding; do not adopt old credentials'
    (set -o noclobber; printf '%s\n' "$CLUSTER_ID" > "$binding") || die 'Cannot reserve binding'
  fi
  if [[ -e "$RECOVERY" || -L "$RECOVERY" ]]; then
    [[ -f "$RECOVERY" ]] && private_mode "$RECOVERY" || die 'Unsafe recovery file'
    jq -e '.root_token|strings|length>0' "$RECOVERY" >/dev/null &&
      jq -e '.unseal_keys_b64|length==3 and all(.[];type=="string" and length>0)' "$RECOVERY" >/dev/null || die 'Incomplete recovery JSON; preserve it'
  else [[ "$create" == yes ]] || die 'Recovery not found'; fi
}
wait_resource() {
  local ns=$1 res=$2 end=$((SECONDS+600)) out
  local args=(--request-timeout=20s)
  [[ -z "$ns" ]] || args+=(-n "$ns")
  while (( SECONDS < end )); do
    if out=$(oc "${args[@]}" get "$res" --ignore-not-found -o name 2>"$SESSION/wait.err"); then
      [[ -z "$out" ]] || return 0
    elif ! grep -Eqi 'not found|notfound|doesn.t have a resource type|could not find the requested resource' "$SESSION/wait.err"; then
      die "Cannot check $ns/$res"
    fi
    sleep 5
  done
  die "Timeout waiting for $ns/$res"
}
wait_ready() { wait_resource "$1" "$2"; oc -n "$1" wait --for=condition=Ready "$2" --timeout=300s; }
require_unsealed() {
  oc -n openbao exec openbao-0 -- bao status -format=json | jq -e '.initialized==true and .sealed==false' >/dev/null || die 'OpenBao not ready'
}
