# Patch 7F.2 — staged network isolation
Add to existing umbrella values.yaml (do not replace it):
```yaml
networkIsolation:
  databases: false
  services: false
  notebooks: false
```
Enable databases first, render, review and sync. Then services, then notebooks, one stage at a time. Roll back by setting the affected flag false, syncing and selectively pruning only datamesh-isolation-* policies (or deleting those exact policies after Git is reverted). Do not blanket prune.

Based on inspected 7D.1 source and 7D.2 patch labels and default ports. Verify live labels/ports and existing policies before enabling. NetworkPolicy is additive; other allow policies may override intended isolation. No default namespace deny. No OpenBao, Keycloak or OPA policy changes in this increment. MinIO router ingress retained for external CI; notebook egress restriction blocks direct external routes as well as internet, package downloads and arbitrary services. DNS uses openshift-dns TCP/UDP 53/5353; verify actual DNS. Existing Trino network policies must permit notebook access. MLflow API remains shared and unauthenticated for allowed notebooks. Marquez API allowed only Airflow and web; external UI must be regression tested. dbt direct database/object-store access not allowed; validate its intended connections before enabling. Trusted application pod access is not user authorization. Host-network and node traffic, privileged users and port-forward require separate controls. No cloud-specific settings.

Validate each stage: admin and regional Trino queries, Jupyter token broker, Airflow DAG, Superset, MLflow tracking and artifact read/write, Marquez UI and lineage, MinIO CI upload. From notebook socket test postgres:5432, minio:9000, hive-metastore:9083 and marquez:5000 should fail after corresponding stage; trino:8080 and mlflow:5000 should succeed. After notebook stage verify external MinIO route is unreachable from notebook. Check DNS separately. If a legitimate dependency fails, revert affected stage and inspect before expanding allowlist. Helm/runtime not tested here.
