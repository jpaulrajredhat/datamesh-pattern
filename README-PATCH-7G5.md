# Patch 7G.5 — Keycloak infrastructure

Fresh cluster only. Do not sync this branch into the existing manually provisioned Keycloak cluster without a separate adoption review (resource ownership, selectors, credentials and TLS). Preserve the existing cluster on its previous revision. The existing RHBK subscription is unchanged. The new Argo application owns PostgreSQL, PVC, Keycloak CR, HTTPS service and route. OpenShift service CA generates TLS; router re-encrypts using service CA trust. ESO Orphan creates the DB secret without deleting it on ExternalSecret removal. No plaintext credentials in Git.

## Fresh cluster sequence
1. Apply 7G.4 configuration patch first, then this patch. Commit and push on a fresh-cluster branch. Run `scripts/deploy-datamesh.sh` and the Helm checks below. Bootstrap with `TARGET_ORIGIN=gitops bash scripts/deploy-datamesh.sh --bootstrap` if gitops is your HTTPS remote.
2. Wait for RHBK CSV Succeeded and Keycloak CRD; check Argo sync. Initialize and unseal OpenBao using existing recovery workflow. Keep recovery JSON private.
3. Run `python3 scripts/bootstrap-keycloak-infrastructure.py "$RECOVERY_FILE"`. This seeds the missing database credential before waiting for PostgreSQL and Keycloak. Rerun after Argo reconciliation if resources are not present yet. If existing credentials are detected, stop and investigate; do not rotate.
4. Check `oc -n keycloak get keycloak,pods,pvc,route,externalsecret` and `oc -n keycloak get endpoints keycloak`. Verify `curl -fsS https://sso.$(oc get ingress.config.openshift.io cluster -o jsonpath='{.spec.domain}')/realms/master/.well-known/openid-configuration`. Use the approved CA if needed, never disable verification. Obtain operator-generated initial admin credentials privately from `keycloak-initial-admin` (confirm actual secret name and keys first). Change temporary password as appropriate.
5. Run `python3 scripts/configure-datamesh.py "$RECOVERY_FILE"` from 7G.4 and then `bash scripts/validate-pattern.sh`. Functional and authorization tests remain required.

## Local render checks
```
DOMAIN=$(oc get ingress.config.openshift.io cluster -o jsonpath='{.spec.domain}')
helm lint charts/all/keycloak --set-string global.localClusterDomain="$DOMAIN"
helm template keycloak charts/all/keycloak -n keycloak --set-string global.localClusterDomain="$DOMAIN"
```
Verify the installed operator CRD supports v2alpha1 and the rendered fields; verify service selectors against actual operator pods and route TLS. Helm and live cluster validation were not available during patch creation. This is a single-instance test baseline, not HA. Registry entitlement and external Ceph capacity are prerequisites. Existing application images and storage settings are untouched.
