#!/usr/bin/env bash
set -euo pipefail
set +x
recovery=${1:?Supply recovery JSON path}
bao() {
  jq -er '.root_token' "$recovery" | oc -n openbao exec -i openbao-0 -- sh -ec 'read -r BAO_TOKEN; export BAO_TOKEN BAO_ADDR=http://127.0.0.1:8200; bao "$@"' sh "$@"
}
path=secret/datamesh/mlflow
if ! payload=$(bao kv get -format=json "$path"); then
  payload=$(python3 -c 'import secrets,json; print(json.dumps(dict(password=secrets.token_hex(32),access_key="mlflow-"+secrets.token_hex(6),secret_key=secrets.token_hex(24))))')
  { jq -er '.root_token' "$recovery"; printf '%s\n' "$payload"; } | oc -n openbao exec -i openbao-0 -- sh -ec 'read -r BAO_TOKEN; export BAO_TOKEN BAO_ADDR=http://127.0.0.1:8200; bao kv put -cas=0 "$1" - >/dev/null' sh "$path"
fi
payload=$(bao kv get -format=json "$path")
printf '%s' "$payload" | jq -e '.data.data | [.password,.access_key,.secret_key] | all(type == "string" and length > 0)' >/dev/null
{ printf '%s\n' "$payload" | jq -r '.data.data.access_key,.data.data.secret_key'; } | oc -n datamesh exec -i deployment/minio -c configure-mc -- sh -ec '
read -r access; read -r secret
mc() { command mc --config-dir /tmp/mc-config "$@"; }
mc mb --ignore-existing local/mlflow-artifacts
cat >/tmp/mlflow-policy.json <<EOF
{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Action":["s3:ListBucket","s3:GetBucketLocation","s3:ListBucketMultipartUploads"],"Resource":["arn:aws:s3:::mlflow-artifacts"]},{"Effect":"Allow","Action":["s3:GetObject","s3:PutObject","s3:DeleteObject","s3:AbortMultipartUpload","s3:ListMultipartUploadParts"],"Resource":["arn:aws:s3:::mlflow-artifacts/*"]}]}
EOF
mc admin policy create local datamesh-mlflow /tmp/mlflow-policy.json
mc admin user add local "$access" "$secret" >/dev/null
mc admin policy attach local datamesh-mlflow --user "$access"
rm -f /tmp/mlflow-policy.json
'
unset payload
echo 'MLflow credentials and bucket policy provisioned'
