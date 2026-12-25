# OPAL server issues its own JWT; no guessed claim layout or local JWT signing.
# Local port-forward uses pinned OpenShift API. No public route needed.
opal_token_claims() {
  local t=$1 segment
  [[ "$t" =~ ^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$ ]] || return 1
  segment=${t#*.}; segment=${segment%%.*}
  [[ "$segment" =~ ^[A-Za-z0-9_-]+$ ]] || return 1
  while (( ${#segment} % 4 )); do segment="$segment="; done
  printf '%s' "$segment" | tr '_-' '/+' | openssl base64 -d -A | jq -e '.exp|numbers'
}
opal_http() {
  # argv contains only public request metadata; auth header is in a private file.
  curl --silent --show-error --noproxy '*' --connect-timeout 5 --max-time 20 "$@"
}
provision_opal() (
  local record old server client ver pub token expiry now pf='' port end status desired live
  trap '[[ -z "$pf" ]] || kill "$pf" 2>/dev/null || true; rm -f "$SESSION/opal-private.pem" "$SESSION/opal-public.pem" "$SESSION/opal.header" "$SESSION/opal.body"' EXIT
  for name in datamesh-opal-server datamesh-opal-client; do wait_resource datamesh "externalsecret/$name"; done
  record=$(kv_read datamesh/opal-server); old=$(jq -c '.data' <<< "$record")
  if [[ $(jq -r '.metadata.version' <<< "$record") == 0 ]]; then
    openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:4096 -out "$SESSION/opal-private.pem" 2>/dev/null
    openssl pkey -in "$SESSION/opal-private.pem" -pubout -out "$SESSION/opal-public.pem"
    server=$( { cat "$SESSION/opal-private.pem" | tr '\n' '_'; printf '\n'; cat "$SESSION/opal-public.pem" | tr '\n' '_'; printf '\n'; random_hex; random_hex; } | jq -Rn '[inputs]|{"private-key":.[0],"public-key":.[1],"master-token":.[2],"webhook-secret":.[3]}')
  else server="$old"; fi
  jq -e '. as $s | all(["private-key","public-key","master-token","webhook-secret"][]; ($s[.]|type)=="string" and ($s[.]|length)>0) and (.["webhook-secret"]|length)>=16' <<< "$server" >/dev/null || die 'Incomplete OPAL server credential'
  # Check stored keypair before any writes.
  jq -r '.["private-key"]' <<< "$server" | tr '_' '\n' > "$SESSION/opal-private.pem"
  jq -r '.["public-key"]' <<< "$server" | tr '_' '\n' > "$SESSION/opal-public.pem"
  [[ $(openssl pkey -in "$SESSION/opal-private.pem" -pubout) == $(openssl pkey -pubin -in "$SESSION/opal-public.pem" -pubout) ]] || die 'OPAL key pair mismatch'
  printf '%s' "$server" | ensure_secret datamesh/opal-server datamesh datamesh-opal-server 'private-key,public-key,master-token,webhook-secret'
  oc -n datamesh rollout status deployment/opal-server --timeout=600s
  oc -n datamesh port-forward --address 127.0.0.1 svc/opal-server :7002 > "$SESSION/opal-pf.log" 2>&1 &
  pf=$!; end=$((SECONDS+30)); port=''
  while (( SECONDS < end )); do
    kill -0 "$pf" 2>/dev/null || die 'OPAL port-forward stopped'
    port=$(sed -n 's/^Forwarding from 127\.0\.0\.1:\([0-9][0-9]*\) -> 7002.*/\1/p' "$SESSION/opal-pf.log" | head -1)
    [[ -z "$port" ]] || break
    sleep 1
  done
  [[ "$port" =~ ^[0-9]+$ ]] || die 'OPAL port-forward timeout'
  local url="http://127.0.0.1:$port"
  # Reject an unauthenticated policy API, not just a successful TCP probe.
  status=$(opal_http -o /dev/null -w '%{http_code}' "$url/data/config")
  case "$status" in 401|403) ;; *) die "OPAL unauthenticated API returned HTTP $status";; esac
  record=$(kv_read datamesh/opal-client); client=$(jq -c '.data' <<< "$record"); ver=$(jq -r '.metadata.version' <<< "$record")
  pub=$(jq -er '.["public-key"]' <<< "$server")
  live=$(optional_json -n datamesh get secret datamesh-opal-client)
  if [[ "$ver" == 0 ]]; then
    [[ -z "$live" ]] || die 'Existing OPAL client secret requires migration'
    expiry=0
  else
    [[ $(jq -er '.["public-key"]' <<< "$client") == "$pub" ]] || die 'OPAL client public key mismatch'
    if [[ -n "$live" ]]; then
      [[ $(jq -er '.data["public-key"]|@base64d' <<< "$live") == "$pub" ]] || die "Existing Kubernetes OPAL public key differs"
    fi
    token=$(jq -er '.["client-token"]|strings|select(length>0)' <<< "$client")
    expiry=$(opal_token_claims "$token") || die 'Invalid existing OPAL token'
    [[ "$expiry" =~ ^[0-9]+$ ]] || die 'Invalid OPAL expiration'
  fi
  now=$(date +%s)
  if (( expiry < now + 864000 )); then
    # Renew only absent or expiring tokens, with CAS. Existing keys never rotate.
    printf 'Authorization: Bearer %s\n' "$(jq -er '.["master-token"]' <<< "$server")" > "$SESSION/opal.header"
    status=$(printf '{"type":"client","ttl":2592000}' | opal_http -X POST -H @"$SESSION/opal.header" -H 'Content-Type: application/json' --data-binary @- -o "$SESSION/opal.body" -w '%{http_code}' "$url/token")
    [[ "$status" == 200 || "$status" == 201 ]] || die "OPAL token issuance failed: HTTP $status"
    token=$(jq -er '.token|strings|select(length>0)' "$SESSION/opal.body")
    expiry=$(opal_token_claims "$token") || die 'Issued JWT lacks expiry'
    [[ "$expiry" =~ ^[0-9]+$ ]] && (( expiry > now + 864000 && expiry <= now + 2592300 )) || die 'Unexpected OPAL token TTL'
    desired=$(printf '%s\n%s\n' "$pub" "$token" | jq -Rn '[inputs]|{"public-key":.[0],"client-token":.[1]}')
    # Verify server accepts token before persistence.
    printf 'Authorization: Bearer %s\n' "$token" > "$SESSION/opal.header"
    status=$(opal_http -H @"$SESSION/opal.header" -o /dev/null -w '%{http_code}' "$url/data/config")
    [[ "$status" == 200 ]] || die "Issued OPAL token rejected: HTTP $status"
    printf '%s' "$desired" | kv_write datamesh/opal-client "$ver"
    client="$desired"
  fi
  printf 'Authorization: Bearer %s\n' "$token" > "$SESSION/opal.header"
  status=$(opal_http -H @"$SESSION/opal.header" -o /dev/null -w '%{http_code}' "$url/data/config")
  [[ "$status" == 200 ]] || die "Stored OPAL client token rejected: HTTP $status"
  sync_secret datamesh datamesh-opal-client "$client"
  # Secret-backed environment values do not reload. If client was running on
  # older credentials, restart only that deployment. Check digest without outputting token.
  local wanted actual
  wanted=$(printf '%s' "$token" | openssl dgst -sha256 | awk '{print $NF}')
  actual=$(oc -n datamesh exec deployment/opal-client -- sh -ec 'printf "%s" "$OPAL_CLIENT_TOKEN"' 2>/dev/null | openssl dgst -sha256 | awk '{print $NF}') || actual=''
  if [[ "$actual" != "$wanted" && -n "$live" ]]; then
    oc -n datamesh rollout restart deployment/opal-client
  fi
  oc -n datamesh rollout status deployment/opal-client --timeout=600s
  actual=$(oc -n datamesh exec deployment/opal-client -- sh -ec 'printf "%s" "$OPAL_CLIENT_TOKEN"' 2>/dev/null | openssl dgst -sha256 | awk '{print $NF}') || die 'Cannot verify running OPAL client credential'
  [[ "$actual" == "$wanted" ]] || die 'OPAL running client credential differs; inspect rollout'
  log 'OPAL JWT issuance/authentication and both deployment rollouts verified'
)
