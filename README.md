# Data Mesh on OpenShift — Validated Pattern

A GitOps-managed reference implementation for domain-oriented analytics, governed data access, data engineering and ML experimentation on Red Hat OpenShift. Built on the Multicloud GitOps Validated Pattern foundation. This repository is a development candidate, not a claim of Red Hat certification or production readiness.

## 1. Use cases

| Use case | Workflow | Expected outcome |
|---|---|---|
| Mortgage analytics | Ingest mortgage data into MinIO, transform with Airflow/dbt, query Iceberg with Trino, explore in notebooks and Superset | Repeatable domain analytics |
| Regional fraud detection | Query synthetic credit-card transactions through Trino from JupyterHub | Regional row filtering and sensitive-column masking |
| Data governance | Authenticate through Keycloak, synchronize groups to Trino, distribute OPA policies through OPAL | Consistent identity-based query authorization |
| ML experimentation | Train/evaluate models in notebooks and record experiments and artifacts in MLflow | Reproducible experiment history |
| Data lineage | Execute instrumented Airflow DAGs and inspect OpenLineage events in Marquez | Visibility into pipeline inputs and outputs |

These are demonstration workflows. Source datasets, DAGs and model artifacts must be supplied or seeded separately where absent. No real payment-card data is required. Data Product Hub and Spark Standalone are outside the current deployment scope; a separate Kubeflow/Spark Operator/KubeRay integration is future work.

## 2. Architecture

### Standalone deployment (current R12 reference)

![Data Mesh architecture on Red Hat OpenShift](images/datamesh-architecture.svg)

The default standalone variant runs on OpenShift. Validated Patterns and Argo CD manage the infrastructure, Keycloak provides application identity, and Trino is the governed SQL entry point. Iceberg REST Catalog stores catalog state in PostgreSQL; MinIO stores the actual Iceberg data and metadata files.

### Component inventory

| Layer | Component | Responsibility |
|---|---|---|
| Platform | Red Hat OpenShift, routes, CSI storage | Run workloads, expose TLS endpoints and provision persistent volumes |
| GitOps | Validated Patterns Operator, Argo CD, Helm, OLM | Reconcile the pattern, install operators and deploy chart resources |
| Identity | Red Hat build of Keycloak Operator, Keycloak, PostgreSQL | Realm, users, groups, OIDC clients and persistent identity state |
| Secrets | OpenBao, External Secrets Operator, Kubernetes Secrets | Store and distribute application credentials |
| Governance | OPAL server, OPAL client / OPA, Trino group sync | Distribute policies, synchronize group membership and enforce SQL authorization |
| Query engine | Trino coordinator and worker | Distributed SQL over Iceberg and PostgreSQL; row filters and column masking |
| Lakehouse | Iceberg REST Catalog 1.2, catalog PostgreSQL | REST catalog and durable catalog state |
| Object storage | MinIO and bucket initialization sidecar | Warehouse, raw data, Airflow DAGs and model artifacts |
| Domain storage | PostgreSQL | Relational source data for governed analytics |
| Orchestration | Airflow, DAG sync, Airflow PostgreSQL | Schedule workflows and synchronize DAG files |
| Transformation | dbt REST API | Run configured data transformations |
| Exploration | JupyterHub, configurable HTTP proxy, JupyterLab user pods | Per-user notebooks, token-based queries and persistent workspaces |
| Business intelligence | Superset, PostgreSQL metadata DB | Dashboards and configured SQL data sources |
| Machine learning | MLflow, OAuth2 proxy, PostgreSQL | Track experiments and store artifacts in MinIO |
| Lineage | Marquez API, web UI, OAuth2 proxy, PostgreSQL | Collect and visualize OpenLineage events |

### Integration and security boundaries

- **Identity:** Keycloak realm `data-product-hub` issues OIDC tokens. JupyterHub passes per-user tokens to Trino; the group-sync sidecar retrieves memberships from Keycloak. Trino consults OPA for query authorization. OPAL distributes the reviewed policy from Git.
- **Secrets:** OpenBao KV v2 holds credentials. ESO reconciles SecretStores and ExternalSecrets into Kubernetes Secrets. Each application consumes its configured secrets.
- **Data access:** Trino queries PostgreSQL and the Iceberg REST Catalog, then reads/writes Iceberg objects in MinIO. The REST service is internal and its chart restricts ingress to Trino pods. Catalog state is stored in a dedicated PostgreSQL database.
- **Workflows:** Airflow synchronizes DAGs from MinIO; configured DAGs can call dbt and emit OpenLineage to Marquez. Notebooks can record experiments in MLflow. Superset requires a configured Trino datasource. These intended integration paths still require functional testing.
- **Deployment:** The Pattern CR creates the GitOps cluster group. Argo CD reconciles child applications and OLM subscriptions. Secure OpenBao initialization and identity provisioning remain explicit administrator stages. Independent applications may reconcile concurrently.

The diagram shows the enabled standalone configuration, not a guarantee of runtime readiness or cross-application sync order. Browser SSO does not automatically provide per-user authorization on every internal API or shared datasource. Review Superset identity propagation, MLflow/Marquez API access and broader network isolation before production.

The Iceberg image is `quay.io/jpaulraj_se_jboss/iceberg-rest-catalog-postgres:1.2` (multi-architecture). Hive Metastore is intentionally removed from the deployment. The pattern does not migrate existing Hive tables.

### Multiregion deployment with ACM (proposed R13)

![Proposed multiregion Data Mesh architecture using ACM](images/datamesh-multiregion-architecture.svg)

**Status:** Planned extension; not implemented or validated by the current standalone installer. The upstream Multicloud GitOps fork provides an ACM hub/spoke variant, but the inherited hub and example managed-cluster configuration still include legacy Vault and demonstration applications. Do not select that inherited variant as a Data Mesh deployment today.

The design uses a management hub running the Validated Patterns Operator, Red Hat Advanced Cluster Management for Kubernetes (ACM) and OpenShift GitOps. ACM places the same regional cluster group on each selected managed OpenShift cluster. The shared Helm chart and policy repository are reused without duplicating application code by geography.

| Responsibility | Management hub | Regional managed cluster |
|---|---|---|
| Cluster lifecycle | ACM import, placement, inventory and status | OpenShift infrastructure and cluster-local PVCs |
| GitOps | Shared pattern configuration and managed-cluster placement | GitOps reconciliation of the reusable regional application stack |
| Identity and secrets | Manage onboarding policy and operational access | Regional Keycloak, OpenBao, ESO and application credentials |
| Policy | Reviewed governance policy repository and ACM cluster policy | OPAL / OPA, Keycloak group sync and Trino authorization |
| Data and catalog | No regional data replication implied | Iceberg REST catalog + PostgreSQL, MinIO, domain data and persistent volumes |
| Data engineering and consumption | Deployment and operational visibility | Airflow, dbt, Marquez, JupyterHub, Superset and MLflow |

**Regional onboarding model.** Use one shared cluster-group definition, not a chart for each region. The planned hub values would use the same `managedClusterGroups` structure as the inherited Multicloud GitOps pattern:

```yaml
clusterGroup:
  name: hub
  managedClusterGroups:
    regionalDataMesh:
      name: datamesh-region
      acmlabels:
        - name: clusterGroup
          value: datamesh-region
```

A proposed `variants/hub/values-datamesh-region.yaml` will declare the regional operator subscriptions, namespaces, projects and applications, reusing `charts/all/datamesh`, `charts/all/keycloak`, `charts/all/openbao` and the existing secret integration charts. Keep `main.variant: standalone` as the default until the new hub variant is implemented and tested. ACM is optional for the standalone deployment and required for this proposed ACM-managed topology.

| Example managed cluster | clusterGroup | datamesh-region |
|---|---|---|
| openshift-na | datamesh-region | na |
| openshift-eu | datamesh-region | eu |
| openshift-apac | datamesh-region | apac |

After R13 implementation, import an available OpenShift cluster into ACM using the documented import workflow, wait until it is accepted and available, and apply the labels on the management hub. For example, to onboard Europe:

```bash
# Illustrative R13 onboarding, not a command to run against the current standalone pattern.
oc --context "$HUB_CONTEXT" label managedcluster openshift-eu \
  clusterGroup=datamesh-region \
  datamesh-region=eu --overwrite
```

The intent is for ACM placement and GitOps to reconcile the same chart on new matching clusters, using cluster-local ingress domains and environment-specific settings. No application-template edits or region-specific chart forks should be required for additional regions. Each newly imported cluster still needs suitable storage, registry access, trusted TLS, secure local credential initialization and functional validation.

Region labels are placement metadata, not a data residency enforcement mechanism. The implementation must explicitly configure regional datasets, identity and policy, isolate persistence, and test permitted and denied access. Shared identity federation, cross-region data replication, disaster recovery and federated Trino queries are separate integration projects, not implied by ACM placement.

**Demonstration and acceptance plan (R13):**

1. Adapt the ACM hub variant, remove inherited Vault/demo applications from that variant, update pattern metadata, and keep standalone behavior intact.
2. Add a single reusable regional cluster group and a safe per-cluster initialization workflow; avoid creating a second standalone Pattern on ACM-managed spokes.
3. Import the first region and verify ACM availability, GitOps sync, local credentials, SSO, Iceberg write/read and policy enforcement.
4. Import a second region using only onboarding metadata and cluster-specific operational settings; verify the same regional application definitions reconcile without modifying shared charts.
5. Verify independent regional storage/catalogs, regional data access restrictions, credential separation and consistent policy revisions. Add further regions using the same onboarding process.

See [Multicloud GitOps managed cluster sites](https://validatedpatterns.io/patterns/multicloud-gitops/mcg-managed-cluster/) and [ClusterGroup in values files](https://validatedpatterns.io/learn/clustergroup-in-values-files/) for the upstream placement model.

## 3. Prerequisites

- Fresh OpenShift cluster with cluster-admin access, working ingress, DNS, trusted TLS and a supported operator catalog.
- Exactly one default dynamic storage class, or adapt the current preflight before using a different arrangement. Ensure sufficient backing capacity and expansion support.
- Registry access to Red Hat and the images referenced by the Helm charts; access to the pattern and policy Git repositories.
- Administrator workstation with `oc`, Helm 3, Git, Bash, jq, OpenSSL and Python 3.9+.
- Use a dedicated fresh-cluster branch. Do not adopt an existing manually provisioned Keycloak instance without reviewing resource ownership and credentials.

Suggested test sizing: 32 vCPU, 128 GiB RAM and 300–500 GiB node root disk for a single-node lab. These are planning estimates, not certified requirements. The full notebook image has previously been reported at approximately 13.58 GiB; image extraction consumes node-local storage independently of PVCs. A 100 GiB root disk caused eviction in the earlier lab. Do not change application images solely to accommodate that lab.

## 4. Repository configuration

| Path | Purpose |
|---|---|
| `values-global.yaml` | Pattern-wide settings |
| `variants/standalone/values-standalone.yaml` | Namespaces, operator subscriptions and GitOps applications |
| `variants/hub/` | Inherited ACM hub and example spoke definitions; proposed R13 adaptation, not the current Data Mesh installation target |
| `charts/all/datamesh/values.yaml` | Effective application defaults |
| `charts/all/keycloak/` | Keycloak CR, PostgreSQL, service CA TLS and route |
| `charts/all/keycloak-credentials/` | Keycloak ExternalSecrets |
| `charts/all/openbao/`, `charts/all/openbao-config/` | Secret backend and Kubernetes integration |
| `scripts/` | Deployment, credential provisioning and validation |

The RHBK operator subscription is already declared under `clusterGroup.subscriptions.rhbk` in the standalone values (`rhbk-operator`, namespace `keycloak`, channel `stable-v26.4`). ESO uses `stable-v1`. Do not install duplicate operators manually.

The umbrella chart retains MinIO at **50Gi** by default (`minio.persistence.size`). The Keycloak chart defaults to 50Gi PostgreSQL storage. Keep existing defaults and set environment-specific overrides in the effective GitOps values for real deployments. Never attempt to shrink a bound PVC. The old lab's manually expanded 100Gi MinIO PVC is a known temporary drift, not a new default.

OPAL policy repository is `https://github.com/jpaulrajredhat/opa-policies.git`, with effective branch `feature/datamesh-security` in the umbrella chart. Verify this branch contains the reviewed policies before deployment; pin reviewed revisions for production.

## 5. Fresh cluster installation

### Recommended: interactive installer

After committing and pushing all patches, use a new cluster with adequate node storage:

```bash
mkdir -p "$HOME/.datamesh-recovery"
chmod 700 "$HOME/.datamesh-recovery"
TARGET_ORIGIN=gitops bash scripts/install-datamesh.sh --install \
  "$HOME/.datamesh-recovery/new-cluster.json" --demo-users
```

Use a unique recovery filename per cluster. Keep the private adjacent `.cluster-id` binding with the recovery file. The installer refuses to reuse it for another cluster or adopt pre-existing application namespaces. The installer confirms the target domain, submits GitOps bootstrap, waits for CRDs, initializes OpenBao if necessary, prompts for manual unseal, provisions Keycloak and application credentials, and runs infrastructure validation. Keycloak admin credentials and demo-user passwords remain interactive. Before resuming, make sure the Pattern was actually submitted; if bootstrap failed before creating any application namespaces, rerun --install. Supply `--ca-file /absolute/path/ca.pem` for a trusted custom CA on installer HTTPS calls. For private ingress CAs, also configure trust in the application images/clients; this flag does not distribute CA material to pods. If bootstrap was submitted and subsequent stages fail, resolve the error and rerun with `--resume` and the same recovery file. Never reuse recovery material across clusters. No automatic pruning or Hive data migration is performed. The staged instructions below remain available for troubleshooting.


The current reference includes the Keycloak operator subscription, Iceberg REST 1.2, automated warehouse initialization and orchestration. No separate historical patches are required once the complete source is present. The test cluster is not the installation target. Use the interactive installer or the staged steps below, not both concurrently.

### Step 1 — Select target and preflight

From the repository root:

```bash
oc whoami --show-server
oc get nodes
oc get clusteroperators
oc get storageclass
export DOMAIN=$(oc get ingress.config.openshift.io cluster -o jsonpath='{.spec.domain}')
printf 'Target domain: %s\n' "$DOMAIN"
git status --short
git branch --show-current
bash scripts/deploy-datamesh.sh
helm lint charts/all/keycloak --set-string global.localClusterDomain="$DOMAIN"
helm template keycloak charts/all/keycloak -n keycloak \
  --set-string global.localClusterDomain="$DOMAIN"
```

Confirm adequate node disk space with the infrastructure administrator. Review rendered resources, especially routes, PVCs, image access and Keycloak CR fields. The existing preflight does not enforce a minimum node disk size.

### Step 2 — Bootstrap the pattern

Commit and push the intended branch first. Use an HTTPS Git remote that the pattern can resolve (example remote name `gitops`).

```bash
TARGET_ORIGIN=gitops bash scripts/deploy-datamesh.sh --bootstrap
```

The script runs prerequisite, schema and cluster validation, then `operator-deploy`. Wait for reconciliation:

```bash
oc get applications.argoproj.io -A
oc get subscriptions,csv -n keycloak
oc get subscriptions,csv -n external-secrets-operator
oc get crd keycloaks.k8s.keycloak.org
oc get pods -n openbao
```

Require successful operator installation and CRDs. Some workloads may wait for secrets at this stage. Do not force-delete resources to resolve expected startup dependencies.

### Step 3 — Initialize and unseal OpenBao

```bash
umask 077
mkdir -p "$HOME/.datamesh-recovery"
chmod 700 "$HOME/.datamesh-recovery"
export RECOVERY_FILE="$HOME/.datamesh-recovery/openbao-${DOMAIN}.json"
bash scripts/openbao-bootstrap.sh "$RECOVERY_FILE"
```

Exit code 2 means manual unseal is required. Back up recovery material securely, outside Git. Use two distinct shares interactively (run the following twice):

```bash
oc -n openbao exec -it openbao-0 -- bao operator unseal
```

```bash
oc -n openbao exec openbao-0 -- bao status
```

Require initialized=true and sealed=false. Never reinitialize an existing OpenBao instance or overwrite its recovery file. If initialization is uncertain, stop and investigate. The current single-instance Shamir configuration requires manual unseal after restart; automatic unseal and HA are future production work.

### Step 4 — Configure Keycloak infrastructure

```bash
python3 scripts/bootstrap-keycloak-infrastructure.py "$RECOVERY_FILE"
```

Enter the exact target domain when prompted. This configures OpenBao, seeds the missing Keycloak database secret, waits for ESO, PostgreSQL and the Keycloak CR. Existing mismatched credentials must be investigated rather than rotated. GitOps owns the infrastructure resources.

```bash
oc -n keycloak get keycloak,pods,pvc,route,externalsecret
oc -n keycloak get endpoints keycloak
curl -fsS "https://sso.${DOMAIN}/realms/master/.well-known/openid-configuration"
```

Verify the service selector matches actual operator pods and that the route uses valid service CA TLS. The re-encrypt route replaces forwarded headers and the Keycloak CR accepts X-Forwarded-* headers; restrict direct access to the Keycloak service to trusted infrastructure before production use. Use an approved CA bundle where necessary; never bypass TLS verification. Obtain the operator-generated initial admin credentials privately (check the actual `keycloak-initial-admin` Secret and keys). Change temporary credentials according to organizational policy.

### Step 5 — Configure Data Mesh applications

```bash
python3 scripts/configure-datamesh.py "$RECOVERY_FILE"
```

For a disposable demo cluster only, use `--demo-users` to provision test users, or run the user provisioning script separately. The runner supports `--ca-file /path/to/ca.pem` for its relevant HTTPS calls. Enter the target domain and administrator credentials when prompted. Do not continue after a cancelled or failed stage.

The runner configures OpenBao/ESO, application credentials, the `data-product-hub` realm and Trino group synchronization, MLflow MinIO bucket policy and five application SSO clients. On resume the Trino client configuration and group paths are verified before updating group-sync configuration; existing client secrets are not rotated. The administrator session refreshes once when a token is rejected with HTTP 401. Demo users are opt-in, and existing UUIDs/passwords are preserved. Rerun only after resolving failed stages; do not reset secrets blindly.

### Step 6 — Validate infrastructure

```bash
bash scripts/validate-pattern.sh
oc get applications.argoproj.io -A
oc -n datamesh get deployments,pods,pvc,route
oc -n keycloak get keycloak,pods,pvc,route
```

Review output, not just the exit code. The validator checks the expected 22 Data Mesh deployments, all required ExternalSecrets, bound PVCs, MinIO warehouse and artifact buckets, the REST catalog configuration, Keycloak readiness, Airflow database/import checks and all eight Argo applications. It returns nonzero on any failed check. Functional workflows are reported as SKIP, not PASS. No standalone Jupyter PVC is rendered when standalone mode is disabled; notebook PVCs are created per user by JupyterHub.

## 6. Application access

Replace `${DOMAIN}` with the detected ingress domain. Discover actual routes using `oc get route -n datamesh` and `oc get route -n keycloak`.

| Application | HTTPS host |
|---|---|
| Keycloak | `sso.${DOMAIN}` |
| Trino | `trino.${DOMAIN}` |
| JupyterHub | `jupyterhub-datamesh.${DOMAIN}` |
| Airflow | `airflow-webserver-datamesh.${DOMAIN}` |
| Superset | `superset-datamesh.${DOMAIN}` |
| MLflow | `mlflow-datamesh.${DOMAIN}` |
| Marquez | `marquez-web-datamesh.${DOMAIN}` |
| MinIO console | `minio-console-datamesh.${DOMAIN}` |
| MinIO API | `minio-api-datamesh.${DOMAIN}` |

MinIO uses its own credentials; do not assume Keycloak browser SSO for MinIO. Internal services should use their Kubernetes service addresses rather than external routes where configured.

## 7. Demonstration identities and security tests

If not created during configuration:

```bash
export SSO_URL="https://sso.${DOMAIN}"
python3 scripts/provision-datamesh-users.py
```

| User | Expected direct group | JupyterHub outcome | Expected Trino policy test |
|---|---|---|---|
| mesh-admin | `/datamesh-admin` | Admit; Hub admin; personal workspace | Authorized administrative queries |
| mortgage-user | `/mortgage` | Admit; personal workspace | Mortgage data access; unrelated domain denied |
| fraud-na-user | `/fraud/NA` | Admit; personal workspace | NA rows only, sensitive fields masked |
| fraud-eu-user | `/fraud/EU` | Admit; personal workspace | EU rows only, sensitive fields masked |
| fraud-apac-user | `/fraud/APAC` | Admit; personal workspace | APAC rows only, sensitive fields masked |
| unauthorized-user | None | Deny admission; no new notebook pod/PVC | Protected queries denied |

Use separate browser sessions. Verify direct memberships and effective inherited roles; unexpected parent `/fraud` memberships must be reviewed. Do not assume user creation alone proves authorization. Test identities and passwords are not production credentials.

### Use case: create a personal Jupyter notebook workspace from user-group membership

![JupyterHub group-based notebook access and governed Trino queries](images/datamesh-jupyter-role-usecase.svg)

**Multi-user workspace topology**

![Multi-user JupyterHub workspace topology with proxy, dynamic pods, persistent volumes and governed Trino access](images/multiuser.svg)

This diagram illustrates a shared JupyterHub route and proxy with on-demand personal notebook pods and persistent workspaces. Its `fraud-us-user` label represents the North America fraud use case (`fraud-na-user`, `/fraud/NA` in this pattern); pod status labels are illustrative.

The current pattern uses Keycloak **group membership** (not a separate notebook-image-per-role mapping) to control JupyterHub admission and Trino data access. Each allowed user receives an isolated, persistent workspace associated with their Keycloak subject UUID, regardless of their human-readable username or domain group. The configuration describes the intended behavior; fresh-cluster functional validation remains required.

1. **Authenticate.** The user opens JupyterHub and signs in through Keycloak (`data-product-hub` realm). The GenericOAuthenticator uses the `sub` claim as the Hub username and reads groups from `oauth_user.groups`. The allowed groups are `/datamesh-admin`, `/mortgage`, `/fraud/NA`, `/fraud/EU` and `/fraud/APAC`. A user without an allowed group is denied admission. The administrator group grants a Hub administrator role; it does not grant automatic access to another user's notebook server (`admin_access = False`).
2. **Spawn.** The user starts their server. JupyterHub refreshes authentication before spawn, and KubeSpawner starts a single-user JupyterLab pod with the configured common notebook image. The pod uses the `datamesh-component=jupyter-singleuser` label.
3. **Provision persistent storage.** KubeSpawner ensures the PVC named `jupyterhub-workspace-{username}`, where `username` is the Keycloak UUID. The default capacity is 10Gi (overridable through Helm values); the cluster storage class provides storage, mounted at `/workspace`. The PVC is retained on normal server stop/start.
4. **Initialize and create notebooks.** The `seed-workspace` init container copies packaged sample notebooks into `/workspace` once, using a marker file and preserving existing filenames. For example, `query_loans.ipynb` and `credit_card_fraud_detection.ipynb` are packaged demonstrations. Users can create new notebooks and edit their own copies in JupyterLab. All admitted roles currently receive the same sample set; the role does not select a different image, notebook template or resource profile.
5. **Query with the user's identity.** The notebook calls `datamesh.connect()`, which requests a short-lived Keycloak access token from the Hub token broker using the running server's Hub API token. The broker validates the subject, expiry and Trino audience. The notebook sends SQL directly to Trino over HTTPS using that returned JWT, not a shared service credential.
6. **Enforce domain and regional authorization.** Trino verifies identity, resolves group memberships synchronized from Keycloak, and consults OPA policies distributed by OPAL. The intended policy determines allowed operations, regional row filters and sensitive-column masks. Notebook file visibility is not a security boundary: for example, a fraud analyst can see the mortgage notebook sample but must not be able to access mortgage data unless independently authorized.

**Implementation references:** `charts/all/datamesh/charts/jupyter/templates/hub-config.yaml` (OIDC, groups, KubeSpawner and token broker), `images/jupyter-singleuser/seed-workspace.py` (one-time sample initialization), `images/jupyter-singleuser/datamesh.py` (per-user connector), and `scripts/provision-datamesh-users.py` (demonstration identities).

**Demonstrate the workflow:** Use separate browser sessions for each role; start an authorized user's notebook server and verify the running pod and personal PVC:

```bash
oc -n datamesh get pods -l datamesh-component=jupyter-singleuser
oc -n datamesh get pvc | grep jupyterhub-workspace
```

Create or edit a notebook in `/workspace`, stop the server, sign in again and verify the file persists. Try an unauthorized identity and verify that no new notebook workload or PVC is created. Test region-matched data access, denied cross-domain operations, token renewal and masking using the smoke tests below. These tests require the reviewed OPA policies and representative synthetic fixtures; group admission by itself does not establish correct query authorization.

### Notebook and Trino smoke test

Log in to JupyterHub as mesh-admin and start a notebook. Use the bundled connector (no shared static token):

```python
from datamesh import connect
conn = connect()
cur = conn.cursor()
for sql in ['SELECT current_user', 'SHOW CATALOGS']:
    cur.execute(sql)
    print(cur.fetchall())
```

After loading the synthetic fraud dataset, run as admin and each regional user:

```sql
SELECT region, count(*) AS rows_visible,
       count(card_number) AS unmasked_cards,
       count(customer_id) AS unmasked_customers
FROM postgres.public.credit_card_transactions_combined
GROUP BY region ORDER BY region;
```

Expect only the permitted region and zero non-null masked fields for regional users under the intended policy. Use synthetic fixtures for all three regions, including APAC, so empty results do not falsely pass. Verify unauthorized queries fail and underlying source tables cannot bypass filters. Check token renewal, user identity isolation and notebook persistence across stop/start. Run the browser-authenticated SQL smoke test from a workstation with the Trino CLI, using the actual Keycloak UUID reported by the demo-user script (not the local macOS account name):

```bash
bash scripts/verify-datamesh-core.sh "$MESH_ADMIN_UUID"
```

The test creates a unique disposable table in `iceberg.validation`, reads back three rows totaling 600, and removes that table. It intentionally does not remove the validation schema. Use a trusted TLS certificate; do not disable certificate verification. This checks an authorized user only; region-specific negative and masking tests remain separate.

### Airflow, MinIO and lineage

```bash
oc -n datamesh exec deployment/airflow -c scheduler -- airflow db check
oc -n datamesh exec deployment/airflow -c scheduler -- airflow dags list
oc -n datamesh exec deployment/airflow -c scheduler -- airflow dags list-import-errors
```

Publish reviewed DAGs to MinIO bucket `airflow`, prefix `dags/`; the DAG sync container copies them into the DAG PVC. Update external CI endpoints for the new cluster if used. Trigger the `datamesh_lineage_smoke` DAG if present, or supply an instrumented test DAG. Require a successful run and verify corresponding jobs, runs and datasets in Marquez. No DAG import errors is not proof of successful execution.

### Superset and MLflow

Test browser SSO and role mapping. Configure a reviewed Trino datasource and verify dashboard queries respect the intended identity model; do not assume a shared service credential propagates user identity. In a notebook, use the configured MLflow tracking endpoint to create a test experiment, log a metric and upload/download a small synthetic artifact. Verify the artifact is stored in `mlflow-artifacts`. Test non-admin browser access and internal API boundaries separately.

## 8. Operations and troubleshooting

| Symptom | Investigation |
|---|---|
| Pod eviction / DiskPressure | Inspect node conditions and events; expand node infrastructure on the new cluster. Application PVC expansion does not enlarge CRI-O storage. |
| ExternalSecret not ready | Check OpenBao seal status, SecretStore readiness and ESO events. Unseal existing instance, then reconcile. |
| Keycloak unavailable | Check operator CSV, CR conditions, database rollout, secret keys, service endpoints and TLS trust. |
| SSO 401/500 | Verify issuer, client ID, callback, audience and matching secrets; refresh expired administrator tokens. |
| Regional query mismatch | Check Keycloak groups, Trino group-sync logs, OPAL policy revision and actual synthetic fixtures. |
| GitOps OutOfSync | Inspect resource differences; reconcile desired values deliberately. Never shrink a PVC. |

```bash
oc get events -n datamesh --sort-by=.lastTimestamp
oc -n datamesh logs deployment/trino -c group-sync --tail=100
oc -n datamesh get externalsecret
oc -n keycloak get externalsecret
oc -n vp-gitops get application datamesh -o json | jq '.status.resources[] | select(.status=="OutOfSync") | {kind,name,status}'
```

Back up Keycloak and application databases, OpenBao storage and recovery material, MinIO data and notebook workspaces before destructive operations. Git is not a data backup. Preserve Keycloak user UUIDs because notebook workspaces and Trino identity depend on them. Validate restore procedures on a separate cluster. Never delete namespaces or PVCs as a routine recovery step.

## 9. Validation status and release gates

Earlier lab evidence: 22 Data Mesh deployment rollouts successful, 19 ExternalSecrets ready, seven existing Argo applications Healthy, Airflow DB connected and no reported DAG import errors. The Iceberg 1.2 REST catalog and MinIO warehouse were tested via Trino with schema/table creation and Parquet/metadata writes; a query returned six rows and sum 1200 after two inserts. The warehouse bucket was created manually in that lab. One MinIO PVC drift remained. The existing Keycloak instance was manually provisioned, so these results do not validate the new Keycloak infrastructure chart. Jupyter notebook spawning was blocked by node disk pressure.

Before declaring a release complete:

- [ ] Render and validate the full pattern and new Keycloak chart against the target CRDs.
- [ ] Deploy from a clean cluster without manually installing Keycloak.
- [ ] Verify startup dependencies and rerun configuration safely after interruption.
- [ ] Confirm all expected GitOps applications are Synced and Healthy.
- [ ] Pass browser SSO, notebook, Trino/Iceberg, regional authorization and masking tests.
- [ ] Pass Airflow execution, lineage, Superset and MLflow artifact tests.
- [ ] Review internal API authorization, TLS, network isolation, backup and recovery.
- [ ] Confirm fresh-cluster execution of the R12 orchestration and PASS/FAIL/SKIP validator.

The current code is a single-instance reference baseline. Production HA, automatic unseal, immutable image/policy pinning, capacity benchmarking and full disaster recovery require further engineering. The installer is interactive; fresh-cluster execution and functional validation remain pending.

## 10. Source and integration tests

Run the release-regression tests from the repository root:

```bash
python3 -m unittest discover -s tests/release -v
```

The inherited upstream CI harness in `tests/ci/` uses the pattern utility container. Set `VP_HUBCONFIG` (and `VP_SPOKECONFIG` if applicable) to the kubeconfig paths and optionally `TARGET_CLUSTERGROUP` to override the default. Run `./pattern.sh make run-ci-tests` and inspect `tests/ci/.results/`. See the test fixtures for the OpenShift dynamic client and use a custom `PATTERN_UTILITY_CONTAINER` if additional dependencies are required.

The inherited multi-cluster interoperability harness in `tests/interop/` requires hub and edge clusters, RHACM management, kubeconfigs and the `oc` client. Set `KUBECONFIG`, `KUBECONFIG_EDGE`, `INFRA_PROVIDER` and optionally `WORKSPACE` (default `/tmp`). In a Python virtual environment, install `tests/interop/requirements.txt` and run `./run_tests.sh` from `tests/interop/`. Inspect its XML results and logs under the workspace. These are upstream framework tests, not proof of Data Mesh functional validation.

The optional `charts/all/datamesh/charts/spark-standalone/` chart contains a Spark master, worker and client. It is disabled in the default stack and has not been validated with the new REST catalog. Treat it as a separate integration project; review its chart values, image/SCC requirements and the job runner under `/opt/spark/scripts/` before enabling it. Verify mounts at `/opt/spark/jobs` and `/opt/spark/scripts`, and inspect master, worker and client logs.

## 11. References

- [Validated Patterns — Multicloud GitOps](https://validatedpatterns.io/patterns/multicloud-gitops/)
- [OpenBao documentation](https://openbao.org/docs/)
- [Keycloak Operator documentation](https://www.keycloak.org/operator/installation)
- [Trino documentation](https://trino.io/docs/current/)

See the repository `LICENSE` for licensing terms. This is the single maintained README. Historical patch and bootstrap notes are available in Git history.
