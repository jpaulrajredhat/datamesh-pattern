# OPAL integration into the existing datamesh Helm release

OPAL Server and Client/embedded OPA deploy into the Helm release namespace (`datamesh`) when `opal.enabled=true`. Trino's existing Keycloak SSO config is unchanged except for the three OPA URLs, which now use `opal-client.datamesh.svc.cluster.local` for a `datamesh` release. No separate Helm release or namespace is required.

Policy Git repository: https://github.com/jpaulrajredhat/opa-policies.git (main).

Deploy from this chart directory:

```bash
helm lint .
helm upgrade datamesh . -n datamesh --reuse-values --set opal.enabled=true --wait --timeout 10m
oc get deployments,services,endpoints -n datamesh | grep opal
oc logs deployment/opal-server -n datamesh --tail=100
oc logs deployment/opal-client -n datamesh --tail=100
```

**CAUTION:** `--reuse-values` is important for preserving currently installed settings, but inspect `helm get values datamesh -n datamesh` and `helm diff` (if installed) before applying. The supplied chart has duplicate OAuth2/internal-communication entries in the existing Trino template; those are not changed by this patch. Do not use this ZIP to override more recent local chart changes. OPAL images use `latest` as in the previously prepared add-on; pin tested versions and verify OpenShift SCC compatibility and OPAL environment variables before production.

**Critical:** OPAL services being ready does not prove Git policies are loaded. Confirm OPA policy decisions for `sovereign/data_access/allow`, `row_filters`, and `column_masks`, and verify the expected Trino JSON response formats before relying on enforcement. Trino will fail closed while OPA is unavailable. Trino may require a coordinator restart to reload modified access-control settings.
