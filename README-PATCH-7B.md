# Patch 7B — Airflow OAuth (Airflow 2.x FAB)

SSO is disabled by default. Before enabling, verify the running webserver:

```sh
oc exec deployment/airflow -n datamesh -c webserver -- airflow version
oc exec deployment/airflow -n datamesh -c webserver -- python -c 'import authlib; from airflow.www.security import AirflowSecurityManager'
oc exec deployment/airflow -n datamesh -c webserver -- python -m pip check
```

If imports fail or version is 3.x, stop: a compatible image or different auth manager is required. No runtime pip installation is attempted.

Create confidential OIDC client `airflow` in `data-product-hub`, standard flow on, direct grants and service accounts off. Exact redirect: `https://<airflow-route>/oauth-authorized/keycloak`. Add groups mapper (full path, groups claim, userinfo enabled). Ensure email is present. Seed secret with `bash scripts/openbao-seed-airflow-oauth.sh "$HOME/openbao-test-recovery.json"`. Existing KV CAS requirements may require a versioned write.

In parent values under existing airflow block add:

```yaml
  sso:
    enabled: true
    issuer: https://sso.apps.ocp.7mwmt.sandbox5169.opentlc.com/realms/data-product-hub
    clientId: airflow
```

Run helm lint and helm template before commit. Sync Argo, verify ExternalSecret and rollout. Test fresh browser, admin, viewer, unauthorized user. Viewer is global read-only, not domain-isolated. Existing sessions may persist; test fresh sessions and revoke old sessions if required. Disable SSO in parent values to roll back to native auth. No database/PVC changes. Secret rotation requires webserver pod restart after ESO sync.
