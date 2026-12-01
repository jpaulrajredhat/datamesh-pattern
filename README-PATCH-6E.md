# Patch 6E — dbt REST API

Preserves the original image and project/profile paths. Enables internal service only.
Merge the dbt block of parent values.yaml if your local file has changed since the source upload.
Run helm lint and helm template before committing. Verify image startup under restricted SCC and inspect dbt profiles without printing credentials.
Optional existingSecret supplies environment variables; configure only after verifying the profile env_var names and provisioning them through OpenBao/External Secrets. No credentials are generated or assumed.
Route is disabled until authentication is implemented. TCP readiness is not a functional dbt test. Trino OAuth workload authentication, dbt execution, Airflow and lineage integration remain unverified.
