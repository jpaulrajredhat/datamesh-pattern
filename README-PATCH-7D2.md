# Patch 7D.2 — Marquez SSO

Based on Patch 7D.1 source plus its delivered patch. Review parent values diff before committing; preserve any newer local settings. Route host is chosen for this cluster. Provision Keycloak client before syncing. Use the exact current client secret from the Credentials tab, not the client UUID or admin token. OpenBao must be unsealed. Seed is create-only. Existing Marquez API and Airflow lineage transport are unchanged.

```sh
python3 scripts/provision-keycloak-marquez.py --sso-url https://sso.apps.ocp.7mwmt.sandbox5169.opentlc.com --route-url https://marquez-web-datamesh.apps.ocp.7mwmt.sandbox5169.opentlc.com
bash scripts/openbao-seed-marquez-oauth.sh "$HOME/openbao-test-recovery.json"
helm lint charts/all/datamesh
helm template datamesh charts/all/datamesh --namespace datamesh -f values-global.yaml -f variants/standalone/values-standalone.yaml -f overrides/values-AWS.yaml --set global.localClusterDomain=apps.ocp.7mwmt.sandbox5169.opentlc.com > /tmp/datamesh-rendered.yaml
git diff --check
```

Commit only the seven patch files. Sync Argo CD without pruning. Verify ExternalSecret datamesh-marquez-oauth Ready, deployment marquez-auth-proxy rollout, route marquez-web points to proxy. Test admin login, dashboard dataset/job loading and lineage graph, non-admin denial, and internal Airflow lineage ingestion. Browser API behavior of existing Marquez Web image must be validated; no separate public API route is added. Internal API remains unauthenticated; domain isolation is not implemented. Rollback: disable datalineage.route.enabled in parent values and sync; remove retired proxy resources only after review. Preserve OpenBao secrets and databases. Helm and live runtime tests not performed in build environment.
