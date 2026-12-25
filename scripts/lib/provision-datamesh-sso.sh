# Merge only absent fields, preserve existing nonempty credentials with CAS.
merge_credential() {
  local path=$1 desired=$2 record=$3 old ver merged
  old=$(jq -c '.data' <<< "$record"); ver=$(jq -r '.metadata.version' <<< "$record")
  merged=$(printf '%s\n%s\n' "$old" "$desired" | jq -ecs '.[0] as $o | .[1] as $d | if all($d|keys[]; . as $k | ($o|has($k)|not) or (($o[$k]|type)=="string" and ($o[$k]|length)>0 and ($k!="client_secret" or $o[$k]==$d[$k]))) then $d+$o else error("Invalid existing credential") end') || die "Invalid existing credential: $path"
  if [[ $(jq -S -c . <<< "$merged") != $(jq -S -c . <<< "$old") ]]; then printf '%s' "$merged" | kv_write "$path" "$ver"; fi
}
provision_sso() {
  local client route callback path host redirect record old matches pkce secret spec id cp config desired name
  # Discover every route before modifying SSO clients.
  local routes=()
  while read -r client route callback path; do
    host=$(admitted_route datamesh "$route")
    routes+=("$client https://$host$callback $path")
  done <<'ROUTES'
airflow airflow-webserver /oauth-authorized/keycloak airflow-oauth
superset superset /oauth-authorized/keycloak superset-oauth
jupyterhub jupyterhub /hub/oauth_callback jupyterhub
mlflow mlflow /oauth2/callback mlflow-oauth
marquez marquez-web /oauth2/callback marquez-oauth
ROUTES
  local row
  for row in "${routes[@]}"; do
    read -r client redirect path <<< "$row"
    record=$(kv_read "datamesh/$path"); old=$(jq -c '.data' <<< "$record")
    matches=$(client_matches "$client"); pkce=false
    [[ "$client" != mlflow && "$client" != marquez ]] || pkce=true
    if [[ "$matches" == '[]' ]]; then
      secret=$(jq -r '.client_secret // empty' <<< "$old")
      [[ -n "$secret" ]] || secret=$(random_hex)
      spec=$(printf '%s' "$secret" | jq -Rs --arg c "$client" --arg r "$redirect" --argjson pk "$pkce" '{clientId:$c,enabled:true,protocol:"openid-connect",publicClient:false,standardFlowEnabled:true,directAccessGrantsEnabled:false,serviceAccountsEnabled:false,implicitFlowEnabled:false,redirectUris:[$r],secret:.} + (if $pk then {attributes:{"pkce.code.challenge.method":"S256"}} else {} end)')
      realm_request POST /clients "$spec" >/dev/null
      matches=$(client_matches "$client")
    fi
    id=$(single_id <<< "$matches"); cp="/clients/$id"
    realm_request GET "$cp" | jq -e --arg r "$redirect" --argjson pk "$pkce" '.enabled==true and .protocol=="openid-connect" and (.publicClient|not) and (.bearerOnly|not) and .standardFlowEnabled==true and (.directAccessGrantsEnabled|not) and (.serviceAccountsEnabled|not) and (.implicitFlowEnabled|not) and .redirectUris==[$r] and (if $pk then .attributes["pkce.code.challenge.method"]=="S256" else true end)' >/dev/null || die "Existing client differs: $client"
    secret=$(realm_request GET "$cp/client-secret" | jq -er '.value|strings|select(length>0)')
    [[ $(jq -r '.client_secret // empty' <<< "$old") == "" || $(jq -r '.client_secret' <<< "$old") == "$secret" ]] || die "Client credential mismatch: $client"
    ensure_mapper "$cp/protocol-mappers/models" "$group_mapper"
    if [[ "$pkce" == true ]]; then ensure_mapper "$cp/protocol-mappers/models" "$(audience_mapper "$client-audience" "$client" true)"; fi
    if [[ "$client" == jupyterhub ]]; then ensure_mapper "$cp/protocol-mappers/models" "$(audience_mapper datamesh-trino-audience trino false)"; fi
    desired=$(printf '%s\n%s\n%s\n' "$secret" "$(random_b64)" "$(random_hex)" | jq -Rn --arg c "$client" --argjson pk "$pkce" '[inputs] | {client_secret:.[0]} + (if $pk then {cookie_secret:.[1]} elif $c=="jupyterhub" then {cookie_secret:.[2],proxy_token:.[1]} else {} end)')
    # JupyterHub proxy token convention is hex, not base64.
    if [[ "$client" == jupyterhub ]]; then
      desired=$(printf '%s\n%s\n' "$desired" "$(random_hex)" | jq -Rc -s 'split("\n")| (.[0]|fromjson)+{proxy_token:.[1]}')
    fi
    merge_credential "datamesh/$path" "$desired" "$record"
    if [[ "$client" == jupyterhub ]]; then
      merge_credential datamesh/jupyterhub-auth-state "$(random_hex | jq -R '{crypt_key:.}')" "$(kv_read datamesh/jupyterhub-auth-state)"
    fi
  done
  for name in datamesh-airflow-oauth datamesh-superset-oauth datamesh-jupyterhub datamesh-mlflow-oauth datamesh-marquez-oauth; do sync_external datamesh "$name"; done
}
