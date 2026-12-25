# KV v2 helpers. Sensitive JSON only through stdin or private session files.
random_hex() { openssl rand -hex 32; }
random_b64() { openssl rand -base64 32 | tr '/+' '_-' | tr -d '\n'; }
bao() {
  { jq -er '.root_token' "$RECOVERY"; cat; } | oc -n openbao exec -i openbao-0 -- sh -ec 'IFS= read -r BAO_TOKEN; export BAO_TOKEN BAO_ADDR=http://127.0.0.1:8200; exec bao "$@"' bao "$@"
}
kv_read() {
  local path=$1 raw
  if raw=$(bao kv get -format=json "secret/$path" </dev/null 2>"$SESSION/bao.err"); then
    jq -e '.data|select((.data|type)=="object" and (.metadata.version|type)=="number")' <<< "$raw"
  elif grep -Fq 'No value found at' "$SESSION/bao.err" || [[ "$raw" == *'No value found at'* ]]; then
    printf '{"data":{},"metadata":{"version":0}}\n'
  else die "OpenBao read failed: $path"; fi
}
kv_write() {
  local path=$1 version=$2
  bao kv put "-cas=$version" "secret/$path" - > /dev/null 2>"$SESSION/bao.err" || die "OpenBao CAS write failed: $path; rerun after review"
}
# Compare keys through jq without command-line secrets.
matches_secret() {
  local expected=$1 live=$2
  printf '%s\n%s\n' "$expected" "$live" | jq -es '.[0] as $e | .[1].data as $a | all($e|to_entries[]; . as $k | ($a[$k.key]//""|@base64d)==$k.value)' >/dev/null
}
# desired JSON via stdin; fixed keys (CSV) optionally must match.
ensure_secret() {
  local path=$1 ns=$2 name=$3 fixed=${4:-} desired record old ver live
  desired=$(cat); record=$(kv_read "$path"); old=$(jq -c '.data' <<< "$record"); ver=$(jq -r '.metadata.version' <<< "$record")
  live=$(optional_json -n "$ns" get secret "$name") || die "Cannot inspect secret: $ns/$name"
  if [[ "$ver" == 0 ]]; then
    [[ -z "$live" ]] || die "Existing Kubernetes credential requires migration: $ns/$name"
    printf '%s' "$desired" | kv_write "$path" 0
    old=$(kv_read "$path" | jq -c '.data')
  fi
  printf '%s\n%s\n' "$desired" "$old" | jq -es --arg fixed "$fixed" '
    .[0] as $d | .[1] as $o |
    all($d|keys[]; ($o[.]|type)=="string" and ($o[.]|length)>0) and
    all($fixed|split(",")[]|select(length>0);$o[.]==$d[.])' >/dev/null || die "Incomplete or inconsistent credential: $path"
  old=$(printf '%s\n%s\n' "$desired" "$old" | jq -cs '.[0] as $d | .[1] | with_entries(select(.key as $k|$d|has($k)))')
  [[ -z "$live" ]] || matches_secret "$old" "$live" || die "Kubernetes credential differs: $ns/$name"
  log "Verified $path"
  sync_secret "$ns" "$name" "$old"
}
sync_secret() {
  local ns=$1 name=$2 expected=$3 end live
  wait_resource "$ns" "externalsecret/$name"
  oc -n "$ns" annotate externalsecret "$name" "force-sync=$(openssl rand -hex 8)" --overwrite >/dev/null
  wait_ready "$ns" "externalsecret/$name"
  end=$((SECONDS+180))
  while (( SECONDS < end )); do
    live=$(optional_json -n "$ns" get secret "$name") || die "Cannot inspect secret: $ns/$name"
    if [[ -n "$live" ]] && matches_secret "$expected" "$live"; then log "Synced $ns/$name"; return; fi
    sleep 5
  done
  die "Secret does not match OpenBao: $ns/$name"
}
# Read live ESO mappings and compare every declared key to KV, no values printed.
sync_external() {
  local ns=$1 name=$2 spec target expected item path property key data value
  wait_resource "$ns" "externalsecret/$name"
  spec=$(oc_json -n "$ns" get "externalsecret/$name")
  target=$(jq -r '.spec.target.name // .metadata.name' <<< "$spec")
  expected='{}'
  while IFS= read -r item; do
    path=$(jq -er '.remoteRef.key' <<< "$item")
    property=$(jq -er '.remoteRef.property' <<< "$item")
    key=$(jq -er '.secretKey' <<< "$item")
    data=$(kv_read "$path")
    value=$(jq -ce --arg k "$property" '.data[$k]|strings|select(length>0)' <<< "$data")
    expected=$(printf '%s\n%s\n' "$expected" "$value" | jq -cs --arg k "$key" '.[0]+{($k):.[1]}')
  done < <(jq -c '.spec.data[]' <<< "$spec")
  [[ "$expected" != '{}' ]] || die "No ESO data mappings: $name"
  # ESO name and target name differ only in general; use actual target.
  oc -n "$ns" annotate externalsecret "$name" "force-sync=$(openssl rand -hex 8)" --overwrite >/dev/null
  wait_ready "$ns" "externalsecret/$name"
  local end=$((SECONDS+180)) live
  while (( SECONDS < end )); do
    live=$(optional_json -n "$ns" get secret "$target") || die "Cannot inspect secret: $ns/$target"
    if [[ -n "$live" ]] && matches_secret "$expected" "$live"; then log "Synced $ns/$target"; return; fi
    sleep 5
  done
  die "ESO mismatch: $ns/$target"
}
