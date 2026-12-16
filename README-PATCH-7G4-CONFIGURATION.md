# Data Mesh configuration consolidation

This patch leaves all charts, images, storage sizes and URLs unchanged. It adds a configuration runner and a validation runner. It is not a fully unattended fresh-cluster installer.

## Fresh cluster sequence

1. Commit and push the patch. Select the intended OpenShift context. Install Helm, oc, jq, Python 3.9+, OpenSSL and Git locally. Use a trusted CA for the cluster routes.
2. Run `TARGET_ORIGIN=gitops bash scripts/deploy-datamesh.sh --bootstrap` (use the actual HTTPS remote name). Wait for GitOps applications and operators to appear. Pending workloads waiting for secrets are expected.
3. **Required external prerequisite:** provision a supported Keycloak CR, PostgreSQL database, TLS and reencrypt route `sso.<cluster-domain>` in namespace `keycloak`. The existing pattern installs the operator and credential integration, not these resources. The existing database Secret `keycloak-pgsql-user` must contain user/password/dbname/host/port. Do not reuse credentials from another cluster. Obtain a master administrator login. This prerequisite is not implemented by this patch.
4. Create a private recovery directory: `mkdir -p ~/.datamesh-recovery; chmod 700 ~/.datamesh-recovery`. Set `RECOVERY_FILE="$HOME/.datamesh-recovery/openbao-$(oc get ingress.config.openshift.io cluster -o jsonpath='{.spec.domain}').json"`. Run `bash scripts/openbao-bootstrap.sh "$RECOVERY_FILE"`. Exit 2 means manual unseal is required. Securely back up recovery shares; unseal interactively with two distinct shares using `oc -n openbao exec -it openbao-0 -- bao operator unseal`. Never reinitialize an existing vault.
5. Run `python3 scripts/configure-datamesh.py "$RECOVERY_FILE"` (optionally `--ca-file /path/to/ca.pem`). The runner confirms the target, configures OpenBao, seeds missing credentials with CAS=0, provisions realm/group sync, MinIO MLflow policy and five SSO clients. Existing realm is not overwritten; existing realm configuration must already be correct. Existing Kubernetes credentials without matching OpenBao entries require manual migration. Rerun after fixing a failed stage. No secret rotation is intended.
6. For disposable test identities only, add `--demo-users`. The existing user script is interactive and may adjust demo group membership. Do not use on production identities.
7. Run `bash scripts/validate-pattern.sh`. Review Argo sync/health and Airflow import output. Test browser SSO for JupyterHub, Trino, Airflow, Superset, MLflow and Marquez. From notebooks test current_user, catalogs, Iceberg write/read, regional row filters, masking and unauthorized access. Run a DAG and confirm lineage. Verify MLflow artifact upload/download. The existing core smoke script assumes a CLI authentication configuration; do not bypass authentication to run it.

## Limitations

No live cluster, image build or Helm rendering was available during patch creation. Python and shell syntax checks only. Keycloak infrastructure provisioning, automated browser/security tests, OpenBao auto-unseal and production backup/restore remain separate tasks. The runner does not modify infrastructure storage. Use a new cluster with adequate node disk capacity. Never commit recovery files or passwords.
