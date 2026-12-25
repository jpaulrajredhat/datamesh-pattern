provision_demo_users() {
  local name group existing id gid password confirm spec paths parent
  while read -r name group; do
    if [[ "$group" != '-' ]]; then realm_request GET "/group-by-path$group" >/dev/null; fi
  done < <(demo_users)
  while read -r name group; do
    existing=$(realm_request GET "/users?username=$name&exact=true" | jq -c --arg n "$name" '[.[]|select(.username==$n)]')
    if [[ "$existing" == '[]' ]]; then
      while :; do
        read -rs -p "Initial password for $name: " password </dev/tty; log ''
        read -rs -p 'Confirm password: ' confirm </dev/tty; log ''
        [[ ${#password} -ge 12 && "$password" == "$confirm" ]] && break
        log 'Use matching passwords of at least 12 characters.'
      done
      spec=$(printf '%s' "$password" | jq -Rs --arg n "$name" '{username:$n,enabled:true,firstName:$n,lastName:"Validation",email:($n+"@example.invalid"),emailVerified:true,credentials:[{type:"password",value:.,temporary:true}]}')
      realm_request POST /users "$spec" >/dev/null
      unset password confirm spec
      existing=$(realm_request GET "/users?username=$name&exact=true" | jq -c --arg n "$name" '[.[]|select(.username==$n)]')
    fi
    id=$(single_id <<< "$existing")
    if [[ "$group" != '-' ]]; then
      gid=$(realm_request GET "/group-by-path$group" | jq -er '.id')
      realm_request PUT "/users/$id/groups/$gid" >/dev/null
    fi
    paths=$(realm_request GET "/users/$id/groups?max=1000" | jq -c '[.[].path]|sort')
    if [[ "$group" == /fraud/* ]] && jq -e 'index("/fraud")!=null' <<< "$paths" >/dev/null; then
      parent=$(realm_request GET /group-by-path/fraud | jq -er '.id')
      realm_request DELETE "/users/$id/groups/$parent" >/dev/null
      paths=$(realm_request GET "/users/$id/groups?max=1000" | jq -c '[.[].path]|sort')
    fi
    jq -e '.[0].enabled==true' <<< "$existing" >/dev/null || die "Demo user disabled: $name"
    jq -e --arg g "$group" 'if $g=="-" then .==[] else .==[$g] end' <<< "$paths" >/dev/null || die "Unexpected groups for $name; review"
    log "Verified demo user: $name"
  done < <(demo_users)
}
demo_users() {
  cat <<'USERS'
mesh-admin /datamesh-admin
mortgage-user /mortgage
fraud-na-user /fraud/NA
fraud-eu-user /fraud/EU
fraud-apac-user /fraud/APAC
unauthorized-user -
USERS
}
