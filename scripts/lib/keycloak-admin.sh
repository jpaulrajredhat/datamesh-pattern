# TLS-only REST transport; secrets passed via files in private pinned session.
kc_curl() {
  local args=(--silent --show-error --connect-timeout 10 --max-time 30 --proto '=https' --noproxy '*')
  [[ -z "${CA_FILE:-}" ]] || args+=(--cacert "$CA_FILE")
  curl "${args[@]}" "$@"
}
# Request form encoded from JSON via jq; no passwords in process arguments.
oauth() {
  local url=$1 form status
  form=$(jq -r 'to_entries|map((.key|@uri)+"="+(.value|@uri))|join("&")')
  status=$(printf '%s' "$form" | kc_curl -o "$SESSION/oauth.json" -w '%{http_code}' -H 'Content-Type: application/x-www-form-urlencoded' --data-binary @- "$url") || die 'OAuth transport failed'
  [[ "$status" == 200 ]] || die "OAuth failed: HTTP $status"
  cat "$SESSION/oauth.json"
}
kc_refresh() {
  local response
  response=$(printf '%s\n%s\n' "$KC_USER" "$KC_PASSWORD" | jq -Rn '[inputs]|{client_id:"admin-cli",grant_type:"password",username:.[0],password:.[1]}' | oauth "$SSO/realms/master/protocol/openid-connect/token")
  KC_TOKEN=$(jq -er '.access_token|strings|select(length>0)' <<< "$response")
}
kc_request() {
  local method=$1 path=$2 payload=${3:-} missing=${4:-no} status attempt
  [[ "$path" == /* && "$path" != //* ]] || die 'Invalid Keycloak API path'
  for attempt in 1 2; do
    [[ -n "${KC_TOKEN:-}" ]] || kc_refresh
    # curl reads bearer header from private file; token never in argv.
    printf 'Authorization: Bearer %s\n' "$KC_TOKEN" > "$SESSION/kc.header"
    local args=(-X "$method" -H @"$SESSION/kc.header" -H 'Content-Type: application/json' -o "$SESSION/kc.body" -w '%{http_code}')
    if [[ -n "$payload" ]]; then
      status=$(printf '%s' "$payload" | kc_curl "${args[@]}" --data-binary @- "$SSO$path") || die 'Keycloak transport failed'
    else status=$(kc_curl "${args[@]}" "$SSO$path") || die 'Keycloak transport failed'; fi
    if [[ "$status" == 401 && "$attempt" == 1 ]]; then kc_refresh; continue; fi
    case "$status" in
      2??) [[ -s "$SESSION/kc.body" ]] && cat "$SESSION/kc.body" || printf 'null\n'; return;;
      404) if [[ "$missing" == yes ]]; then printf 'null\n'; return; fi;;
    esac
    die "Keycloak $method $path: HTTP $status"
  done
  die 'Keycloak authorization failed'
}
realm_request() { kc_request "$1" "$KC_REALM${2:-}" "${3:-}" "${4:-no}"; }
client_matches() { realm_request GET "/clients?clientId=$1" | jq -c --arg id "$1" '[.[]|select(.clientId==$id)]'; }
single_id() { jq -er 'if length==1 then .[0].id|strings else error("Expected exactly one match") end'; }
group_mapper='{"name":"groups","protocol":"openid-connect","protocolMapper":"oidc-group-membership-mapper","consentRequired":false,"config":{"full.path":"true","id.token.claim":"true","access.token.claim":"true","userinfo.token.claim":"true","claim.name":"groups"}}'
audience_mapper() {
  jq -nc --arg n "$1" --arg a "$2" --arg id "$3" '{name:$n,protocol:"openid-connect",protocolMapper:"oidc-audience-mapper",consentRequired:false,config:{"included.client.audience":$a,"access.token.claim":"true","id.token.claim":$id}}'
}
ensure_mapper() {
  local path=$1 desired=$2 update=${3:-no} found
  found=$(realm_request GET "$path" | jq -c --arg n "$(jq -r .name <<< "$desired")" '[.[]|select(.name==$n)]')
  case $(jq length <<< "$found") in
    0) realm_request POST "$path" "$desired" >/dev/null;;
    1) if ! printf '%s\n%s\n' "$found" "$desired" | jq -es '.[0][0] as $a | .[1] as $d | $a.protocolMapper==$d.protocolMapper and all($d.config|to_entries[]; $a.config[.key]==.value)' >/dev/null; then
         [[ "$update" == yes ]] || die 'Existing mapper differs; review'
         realm_request PUT "$path/$(jq -r '.[0].id' <<< "$found")" "$(printf '%s\n%s\n' "$found" "$desired" | jq -cs '.[0][0]+.[1]')" >/dev/null
       fi;;
    *) die 'Ambiguous protocol mapper';;
  esac
}
# Confirm admitted HTTPS route before using callbacks.
admitted_route() {
  local ns=$1 name=$2 end=$((SECONDS+300)) raw
  wait_resource "$ns" "route/$name"
  while (( SECONDS < end )); do
    raw=$(oc_json -n "$ns" get route "$name")
    if jq -e '.spec.host as $h | .spec.tls!=null and any(.status.ingress[]?; .host==$h and any(.conditions[]?;.type=="Admitted" and .status=="True"))' <<< "$raw" >/dev/null; then
      jq -er '.spec.host | select(test("^[A-Za-z0-9.-]+$"))' <<< "$raw"; return
    fi
    sleep 5
  done
  die "TLS route not admitted: $name"
}
