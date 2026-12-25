seed_base() {
  local path=$1 name=$2 fixed=$3
  ensure_secret "datamesh/$path" datamesh "$name" "$fixed"
}
bootstrap_keycloak() {
  wait_ready keycloak secretstore/openbao
  random_hex | jq -R '{user:"keycloak",password:.,dbname:"keycloak",host:"keycloak-pgsql",port:"5432"}' | ensure_secret keycloak/postgresql keycloak keycloak-pgsql-user user,dbname,host,port
  oc -n keycloak rollout status deployment/keycloak-pgsql --timeout=600s
  oc -n keycloak wait --for=condition=Ready keycloak/keycloak --timeout=600s
}
configure_base() {
  local secret
  wait_ready datamesh secretstore/openbao
  { random_hex; random_hex; } | jq -Rn '[inputs]|{user:"airflow",dbname:"airflow",password:.[0],admin:.[1]}' | seed_base postgres datamesh-postgres user,dbname
  { random_hex; random_hex; } | jq -Rn '[inputs]|{user:"iceberg",dbname:"iceberg_catalog",password:.[0],admin:.[1]}' | seed_base iceberg-db datamesh-iceberg-db user,dbname
  random_hex | jq -R '{AWS_ACCESS_KEY_ID:"datameshadmin",AWS_SECRET_ACCESS_KEY:.,S3_URL:"http://minio:9000"}' | seed_base minio minio-credentials S3_URL
  random_hex | jq -R '{TRINO_SHARED_SECRET:.}' | seed_base trino datamesh-trino ''
  { random_hex; random_b64; printf '\n'; random_hex; random_hex; } | jq -Rn '[inputs]|{password:.[0],fernet:.[1],web_secret:.[2],admin_password:.[3]}' | seed_base airflow datamesh-airflow ''
  { random_hex; random_hex; random_hex; } | jq -Rn '[inputs]|{password:.[0],secret_key:.[1],admin_password:.[2]}' | seed_base superset datamesh-superset ''
  random_hex | jq -R '{password:.}' | seed_base marquez-db datamesh-marquez-db ''
  { random_hex; printf 'mlflow-%s\n' "$(openssl rand -hex 6)"; random_hex; } | jq -Rn '[inputs]|{password:.[0],access_key:.[1],secret_key:.[2]}' | seed_base mlflow datamesh-mlflow ''
  random_hex | jq -R '{"client-secret":.}' | seed_base trino-group-sync trino-group-sync ''
  random_hex | jq -R '{"client-secret":.}' | ensure_secret keycloak/datamesh-clients keycloak datamesh-client-credentials ''
  kv_read keycloak/datamesh-clients | jq -c '.data|{"client-secret":.["client-secret"]}' | seed_base trino-oauth2 datamesh-trino-oauth2 client-secret
  if [[ -n $(optional_json -n datamesh get externalsecret datamesh-jupyter) ]]; then
    random_hex | jq -R '{token:.}' | seed_base jupyter datamesh-jupyter ''
  fi
}
