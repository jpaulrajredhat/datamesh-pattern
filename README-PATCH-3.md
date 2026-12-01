# Patch 3: existing-cluster credential integration
Seed before pushing Git changes. Run from repository root. Review diff of standalone values (based on supplied current file). The subscription and OperatorGroup use existing names; inspect rendered parent manifests before sync to confirm no duplicate or scope change. Existing database, TLS, route, realm and Keycloak CR are deliberately not adopted or replaced by this patch. Fresh deployment requires separate provisioning of these resources. Do not rotate passwords using this patch.

1. `bash scripts/openbao-seed-keycloak.sh "$HOME/openbao-test-recovery.json"` (one-time; fails safely if KV entry already exists; investigate rather than overwrite).
2. `helm lint charts/all/keycloak-credentials` and `helm template keycloak-credentials charts/all/keycloak-credentials -n keycloak`.
3. `./pattern.sh make validate-schema` and `git diff --check`. Inspect parent desired manifests for existing subscription name and OperatorGroup scope before pushing.
4. Commit only patch files and push. Check Argo CD applications, then `bash scripts/verify-keycloak-credentials.sh`.
5. Verify login using existing HTTPS route. Readiness checks do not prove user login or password rotation.

Rollback: remove the credentials application from desired configuration and prune only its ExternalSecret/application after checking ownership; Merge/Retain preserves the existing Secret. Do not delete the database PVC or subscription. Keep the OpenBao KV entry.
