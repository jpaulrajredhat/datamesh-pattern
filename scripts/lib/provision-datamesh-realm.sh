provision_realm() {
  local secret sync_secret root matches id config redirect account management roles scopes sid access token_form ep
  secret=$(kv_read keycloak/datamesh-clients | jq -er '.data["client-secret"]')
  redirect="https://trino.$DOMAIN/oauth2/callback"
  root=$(realm_request GET '' '' yes)
  if [[ "$root" == null ]]; then
    config=$(printf '%s\n%s\n' "$secret" "$group_mapper" | jq -Rn --arg redirect "$redirect" '[inputs] as $i | ($i[1]|fromjson) as $m | {realm:"data-product-hub",enabled:true,sslRequired:"all",registrationAllowed:false,clients:[{clientId:"trino",enabled:true,protocol:"openid-connect",publicClient:false,secret:$i[0],standardFlowEnabled:true,directAccessGrantsEnabled:false,serviceAccountsEnabled:false,redirectUris:[$redirect],protocolMappers:[$m]},{clientId:"dataproduct-web",enabled:false,publicClient:true,protocol:"openid-connect",standardFlowEnabled:true,directAccessGrantsEnabled:false,attributes:{"pkce.code.challenge.method":"S256"},protocolMappers:[$m]},{clientId:"dataproduct-api",enabled:false,bearerOnly:true,protocol:"openid-connect"}],groups:[{name:"datamesh-admin"},{name:"mortgage"},{name:"fraud",subGroups:[{name:"NA"},{name:"EU"},{name:"APAC"}]}]}')
    kc_request POST /admin/realms "$config" >/dev/null
  else jq -e '.enabled==true' <<< "$root" >/dev/null || die 'Existing realm disabled'; fi
  id=$(client_matches trino | single_id)
  realm_request GET "/clients/$id" | jq -e --arg r "$redirect" '.enabled==true and .publicClient==false and .standardFlowEnabled==true and (.directAccessGrantsEnabled|not) and (.serviceAccountsEnabled|not) and .redirectUris==[$r]' >/dev/null || die 'Unsafe existing Trino client'
  [[ $(realm_request GET "/clients/$id/client-secret" | jq -er '.value') == "$secret" ]] || die 'Trino secret mismatch'
  local g
  for g in /datamesh-admin /mortgage /fraud/NA /fraud/EU /fraud/APAC; do realm_request GET "/group-by-path$g" >/dev/null; done
  sync_secret=$(kv_read datamesh/trino-group-sync | jq -er '.data["client-secret"]')
  matches=$(client_matches trino-group-sync)
  if [[ "$matches" == '[]' ]]; then
    config=$(printf '%s' "$sync_secret" | jq -Rs '{clientId:"trino-group-sync",enabled:true,protocol:"openid-connect",publicClient:false,secret:.,standardFlowEnabled:false,directAccessGrantsEnabled:false,serviceAccountsEnabled:true,fullScopeAllowed:true}')
    realm_request POST /clients "$config" >/dev/null
    matches=$(client_matches trino-group-sync)
  fi
  id=$(single_id <<< "$matches")
  realm_request GET "/clients/$id" | jq -e '.enabled==true and .serviceAccountsEnabled==true and (.publicClient|not) and (.standardFlowEnabled|not) and (.directAccessGrantsEnabled|not)' >/dev/null || die 'Unsafe group-sync client'
  [[ $(realm_request GET "/clients/$id/client-secret" | jq -er '.value') == "$sync_secret" ]] || die 'Group-sync secret mismatch'
  account=$(realm_request GET "/clients/$id/service-account-user" | jq -er '.id')
  management=$(client_matches realm-management | single_id)
  roles=$( { realm_request GET "/clients/$management/roles/view-users"; realm_request GET "/clients/$management/roles/query-groups"; } | jq -cs '.')
  realm_request POST "/users/$account/role-mappings/clients/$management" "$roles" >/dev/null
  ensure_mapper "/clients/$id/protocol-mappers/models" "$(audience_mapper group-sync-audience trino-group-sync false)" yes
  scopes=$(realm_request GET /client-scopes | jq -c '[.[]|select(.name=="kc-admin-api")]')
  if [[ "$scopes" != '[]' ]]; then
    sid=$(single_id <<< "$scopes")
    if ! realm_request GET "/clients/$id/default-client-scopes" | jq -e --arg id "$sid" 'any(.[];.id==$id)' >/dev/null; then
      realm_request PUT "/clients/$id/default-client-scopes/$sid" >/dev/null
    fi
  fi
  token_form=$(printf '%s' "$sync_secret" | jq -Rs '{client_id:"trino-group-sync",client_secret:.,grant_type:"client_credentials"}')
  access=$(printf '%s' "$token_form" | oauth "$SSO/realms/data-product-hub/protocol/openid-connect/token" | jq -er '.access_token')
  printf '%s\n%s\n' "$token_form" "$access" | jq -Rc -s 'split("\n")|.[0] as $f|($f|fromjson|del(.grant_type))+{token:.[1]}' | oauth "$SSO/realms/data-product-hub/protocol/openid-connect/token/introspect" | jq -e '.active==true' >/dev/null
  printf 'Authorization: Bearer %s\n' "$access" > "$SESSION/group.header"
  for ep in 'users?first=0&max=1' 'groups?first=0&max=1'; do
    kc_curl --fail -H @"$SESSION/group.header" "$SSO$KC_REALM/$ep" | jq -e 'type=="array"' >/dev/null
  done
  log 'Keycloak realm and group sync verified'
}
