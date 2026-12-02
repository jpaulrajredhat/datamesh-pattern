# Patch 7E.7 — Airflow DAG synchronization

Initial init container downloads DAGs before Airflow starts; continuous sidecar syncs every 60 seconds. Uses existing minio-credentials Secret and internal S3_URL. Downloaded files live in /opt/airflow/dags/minio-sync, avoiding the existing smoke DAG mount. Airflow recursively discovers DAGs. Deletion disabled by default. Existing local DAGs are retained; check for duplicate DAG IDs if files were previously copied manually.

Apply from repository root, run helm lint and helm template, inspect diff, commit the four chart files and this README, push feature/datamesh-security and sync Argo CD without pruning. Deployment uses Recreate, so expect brief Airflow downtime. Initial sync failure blocks startup; inspect dag-sync-initial logs. Image availability, arbitrary UID compatibility, PVC write access and live Helm rendering require cluster validation. Existing MinIO credentials are shared/root; replace with a dedicated read-only Secret via OpenBao for production. No credential values included.

Verify: oc logs -n datamesh deployment/airflow -c dag-sync-initial; oc logs -n datamesh deployment/airflow -c dag-sync; oc exec -n datamesh deployment/airflow -c scheduler -- airflow dags list-import-errors. Disable airflow.dagSync.enabled to roll back; downloaded files remain on PVC. Sync is not a transactional multi-file release.
