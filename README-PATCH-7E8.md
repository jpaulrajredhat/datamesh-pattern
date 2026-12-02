# Patch 7E.8 — Airflow runtime connections

Uses existing ESO-managed secrets; no new secret values or OpenBao paths. PostgreSQL ID `postgres_database_conn`; MinIO ID `aws_default` (change in values if DAGs expect another ID). Custom backend precedes environment and metadata DB connections. Existing manually created connection is not deleted. Airflow may fall back to other backends if custom backend errors; remove the old manual connection only after validation. Connections from external backends are not listed in the Airflow UI/CLI list. Existing DAG sync sidecar is unchanged and still requires restart for environment credential rotation. Mounted secrets refresh eventually; active tasks/hooks may retain credentials. Shared credentials are not least privilege. No Trino connection is provisioned.

## Deploy
Unzip at repository root, review git diff, run `helm lint charts/all/datamesh` and `helm template datamesh charts/all/datamesh --namespace datamesh > /tmp/datamesh-rendered.yaml`. Commit only patch files and push feature/datamesh-security. Refresh Argo CD; do not enable pruning. Sync ConfigMap and Deployment together. Expect brief Airflow restart (Recreate strategy).

## Verify
```sh
oc rollout status deployment/airflow -n datamesh --timeout=300s
oc exec -n datamesh deployment/airflow -c scheduler -- python -c 'from airflow.configuration import ensure_secrets_loaded; from airflow.providers.postgres.hooks.postgres import PostgresHook; b=ensure_secrets_loaded()[0]; assert type(b).__name__=="DatameshBackend"; assert b.get_connection("postgres_database_conn").conn_type=="postgres"; print(PostgresHook(postgres_conn_id="postgres_database_conn").get_first("SELECT current_database(), current_user"))'
oc exec -n datamesh deployment/airflow -c scheduler -- python -c 'from airflow.providers.amazon.aws.hooks.s3 import S3Hook; print(S3Hook(aws_conn_id="aws_default").check_for_bucket("airflow"))'
```
Amazon provider must be installed for S3 hook test. Verify DAG execution and logs. Do not print connection objects or secret contents. After validation optionally delete manual metadata connection using `airflow connections delete postgres_database_conn` in scheduler. Rollback by setting airflow.connections.enabled false and syncing; retain manual connection until rollback is no longer needed.

Validation: YAML values parsed, embedded Python compiled; Helm and live Airflow integration not tested here.
