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

### Standalone deployment (current reference)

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

### Multiregion deployment with ACM (R15 integration)

![Multiregion Data Mesh architecture using ACM](images/datamesh-multiregion-architecture.svg)

The same application charts serve all deployments. Use one of three paths:

| Mode | Target | Lifecycle owner | Status |
|---|---|---|---|
| Standalone (default) | Clean OpenShift cluster | Validated Patterns Operator | Existing R14 workflow |
| Existing ACM hub / local region | OpenShift with ACM, GitOps 1.22 and ESO | Existing ACM and Argo CD | R15 integration; live validation pending |
| Native ACM hub + spokes | Clean OpenShift hub with imported regions | Validated Patterns Operator and ACM | Declarative hub/spoke configuration; integration preview |

An existing hub is **not** a clean installation. R15 does not replace its Pattern CR, install duplicate ACM/GitOps/ESO operators, or adopt its unrelated Argo applications. The Data Mesh root uses a dedicated Argo CD project, and ACM places the regional root on the standard `local-cluster`. Only that cluster is targeted by the existing-hub integration.

```mermaid
flowchart TD
    Git[Data Mesh Git repository] --> Root[Dedicated Data Mesh Argo root]
    Root --> Placement[ACM Placement + ConfigurationPolicy]
    Placement --> Local[local-cluster regional root]
    Local --> Mesh[Data Mesh application charts]
    Local --> Identity[Keycloak + OpenBao]
    ESO[Existing External Secrets Operator] --> Identity
    Mesh --> Catalog[Trino + Iceberg REST + PostgreSQL + MinIO]
    Mesh --> Tools[JupyterHub + Airflow + dbt + Superset + MLflow + Marquez + OPAL]
```

For the separate native hub mode, `variants/hub/values-hub.yaml` defines ACM and the Data Mesh stack in place of the inherited demo/Vault applications. The reusable `variants/hub/values-datamesh-region.yaml` defines the regional stack. The hub selects imported OpenShift clusters with `clusterGroup=datamesh-region`, excluding its own local cluster. Additional geographic labels are onboarding metadata rather than separate chart definitions.

| Managed cluster example | clusterGroup | datamesh-region |
|---|---|---|
| openshift-na | datamesh-region | na |
| openshift-eu | datamesh-region | eu |
| openshift-apac | datamesh-region | apac |

This is the intended native multi-region extension, not a claim of completed multi-cluster validation. Existing-hub mode deliberately refuses remote placement. Do not label remote sites for automatic deployment until the native regional GitOps reconciliation and per-spoke credential bootstrap have been validated. The current bootstrap guard supports the local ACM deployment and native hub/standalone; it intentionally refuses unverified spoke environments.

Each region requires suitable storage, trusted TLS, cluster-local secrets and individual functional validation. Region labels are placement metadata, not data residency enforcement. Shared identity federation, data replication, disaster recovery and cross-region Trino federation are separate projects.

See [Multicloud GitOps managed cluster sites](https://validatedpatterns.io/patterns/multicloud-gitops/mcg-managed-cluster/) and [ClusterGroup in values files](https://validatedpatterns.io/learn/clustergroup-in-values-files/) for the upstream placement model.

## 3. Prerequisites

- OpenShift with cluster-admin access, working ingress, DNS, trusted TLS and a supported operator catalog. R15 preflight restricts the target to OCP 4.18–4.22; verify actual operator support for the selected version. A native deployment requires a clean cluster; the existing-hub mode requires ready ACM, GitOps 1.22 and ESO.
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
| `variants/hub/` | Native ACM hub and reusable regional cluster group (preview) |
| `charts/all/datamesh-acm/` | Existing-hub integration: ACM placement, cluster set binding and policy |
| `charts/all/datamesh-region/` | Regional GitOps app-of-apps for the existing hub |
| `charts/all/datamesh/values.yaml` | Effective application defaults |
| `charts/all/keycloak/` | Keycloak CR, PostgreSQL, service CA TLS and route |
| `charts/all/keycloak-credentials/` | Keycloak ExternalSecrets |
| `charts/all/openbao/`, `charts/all/openbao-config/` | Secret backend and Kubernetes integration |
| `scripts/` | OpenBao bootstrap, application configuration and validation |

The RHBK operator subscription is already declared under `clusterGroup.subscriptions.rhbk` in the standalone values (`rhbk-operator`, namespace `keycloak`, channel `stable-v26.4`). ESO uses `stable-v1`. Do not install duplicate operators manually.

The umbrella chart retains MinIO at **50Gi** by default (`minio.persistence.size`). The Keycloak chart defaults to 50Gi PostgreSQL storage. Keep existing defaults and set environment-specific overrides in the effective GitOps values for real deployments. Never attempt to shrink a bound PVC. The old lab's manually expanded 100Gi MinIO PVC is a known temporary drift, not a new default.

OPAL policy repository is `https://github.com/jpaulrajredhat/opa-policies.git`, with effective branch `feature/datamesh-security` in the umbrella chart. Verify this branch contains the reviewed policies before deployment; pin reviewed revisions for production.

## 5. Installation

### Option A — Existing ACM hub, local region

Use this option when an existing Pattern (for example Multicloud GitOps) or another approved installation already owns ACM, Argo CD and ESO. Keep that installation intact. The only direct API creates are the dedicated Data Mesh `AppProject` and root `Application`; all application infrastructure, including the Keycloak subscription, comes from GitOps. No per-environment workload manifests or manual `oc apply` are needed.

From the repository root, commit and push the changes first. Choose the correct OpenShift context and confirm that your HTTPS Git remote points at the published branch:

```bash
export TARGET_ORIGIN=gitops
./pattern.sh make datamesh-acm-preflight
./pattern.sh make datamesh-acm-deploy
```

If multiple Argo CD instances exist, explicitly select the intended one with `VP_DATAMESH_ARGO_NAMESPACE`. Otherwise the script discovers the unique available instance. The script verifies the local ACM cluster is joined, available, and in the default cluster set; checks the configuration-policy controller, required CRDs, ESO, node pressure, storage and Git revision; renders the integration charts; and refuses namespace, application or operator ownership collisions. Deployment requires confirmation of the discovered cluster domain. Repeating the same registration does not recreate or update an existing matching root.

Monitor the placement and applications:

```bash
oc get placement,placementdecision,policy -n datamesh-management
oc get applications.argoproj.io -A
oc get subscriptions,csv -n keycloak
oc get pods -n openbao
```

The placement must select **only local-cluster**. Wait for `datamesh-acm`, `datamesh-region-root` and the six child applications to appear. Then proceed directly to **Step 3** below, using a new recovery path for this cluster. The existing ESO application is not installed or managed by Data Mesh. The validator checks only the eight Data Mesh-owned applications in this mode.

### Option B — Native Validated Pattern (clean cluster)

The framework is the only deployment engine. `pattern.sh` and the Patterns Operator create the Argo CD applications, subscriptions, namespaces and Helm-managed resources. The three local scripts initialize credentials and validate the already-deployed infrastructure; they never submit or install a Pattern.

Use `operator-deploy` rather than `make install` for this custom OpenBao backend: the former skips the framework's secret-loading phase. OpenBao initialization and unseal must occur using the dedicated workflow below. The official [framework installation targets](https://validatedpatterns.io/patterns/aap-starter-kit/installation-details/) distinguish those two operations.

### Step 1 — Select target and verify the published branch

Use a fresh, dedicated application environment on a supported OpenShift cluster. On a reused cluster, complete the approved uninstall and check retained PVs first (see below). Do not deploy on top of the old Hive catalog or a manually configured Keycloak instance.

From the repository root:

```bash
oc whoami --show-server
oc get nodes
oc get clusteroperators
oc get storageclass
git status --short
git branch --show-current
git remote -v

export TARGET_ORIGIN=gitops
bash scripts/validate-pattern.sh --preflight
./pattern.sh make validate-prereq
./pattern.sh make validate-schema
./pattern.sh make validate-cluster
```

Use the HTTPS remote pointing to your published repository; `TARGET_ORIGIN` is a **Git remote name**, not the branch. Commit and push all changes to the selected branch before preflight. The read-only preflight checks the current cluster, fresh namespaces, default storage class, node pressure, published Git revision and local Helm rendering. It does not enforce minimum node disk capacity; confirm that separately.

### Step 2 — Deploy through the Validated Patterns framework

```bash
TARGET_ORIGIN=gitops ./pattern.sh make operator-deploy
```

Monitor the Pattern and bootstrap resources:

```bash
oc get pattern -A
oc get applications.argoproj.io -A
oc get subscriptions,csv -n keycloak
oc get subscriptions,csv -n external-secrets-operator
oc get pods -n openbao
```

Wait for the native `datamesh` Pattern to appear. OpenBao may initially be sealed; the application pods may wait for secrets. These startup dependencies are expected. Do not wait for every application to become healthy before initialization.

For a clean native ACM hub, the R15 preview uses the same framework with `TARGET_VARIANT=hub` for both preflight and deployment. Do not use it on an existing ACM hub. Native ACM hub/spoke reconciliation remains a separate live validation gate.

### Step 3 — Initialize, unseal and configure OpenBao

```bash
umask 077
mkdir -p "$HOME/.datamesh-recovery"
chmod 700 "$HOME/.datamesh-recovery"
export RECOVERY_FILE="$HOME/.datamesh-recovery/datamesh-$(date +%Y%m%d-%H%M%S).json"

bash scripts/bootstrap-openbao.sh "$RECOVERY_FILE"
```

Confirm the displayed cluster domain. For a new OpenBao instance the script creates a private recovery JSON and adjacent `.cluster-id` file, then prompts you to enter two distinct unseal shares interactively. Keep recovery material backed up securely outside Git; do not paste keys into a shell command, commit them, or send them in chat. It configures the KV v2 backend, scoped Kubernetes authentication roles and ESO read policies.

For a retry, reuse the original path and matching cluster-binding file. Never generate a replacement recovery file for an initialized instance. The script refuses unbound or foreign-cluster recovery material, unsafe local permissions and reinitialization with an existing recovery file. Preserve an incomplete initialization response and investigate rather than deleting it. After a restart, rerun the same bootstrap command to unseal again. Auto-unseal and HA are not implemented.

### Step 4 — Configure Keycloak and applications

```bash
python3 scripts/configure-datamesh.py "$RECOVERY_FILE" --demo-users
```

Omit `--demo-users` outside a disposable validation environment. Supply `--ca-file /absolute/path/ca.pem` for a trusted ingress CA where needed; this does not distribute CA trust into application containers. The command pins the selected OpenShift context, verifies the private recovery file and OpenBao state, waits for CRDs and Keycloak resources, seeds the missing PostgreSQL credential, and waits for Keycloak to become available. Then it provisions application credentials, verifies ESO synchronization against OpenBao values, creates/verifies the realm and group synchronization client, configures the MLflow MinIO bucket policy, and provisions five SSO clients. Enter the operator-generated Keycloak master administrator credentials when prompted. Obtain them privately from the actual `keycloak-initial-admin` Secret and change temporary credentials according to your organizational policy. Demo passwords are prompted interactively.

The same command can be rerun after resolving a failure. Existing credentials and UUIDs are preserved; mismatched credentials stop the workflow instead of rotating them. On an existing realm the Trino client configuration and group paths are checked. The administrator session refreshes once on HTTP 401. Do not run concurrent initialization sessions against the same cluster. No migration of legacy Hive tables is performed.

Inspect Keycloak routing if configuration fails:

```bash
oc -n keycloak get keycloak,pods,pvc,route,externalsecret
oc -n keycloak get endpoints keycloak
DOMAIN=$(oc get ingress.config.openshift.io cluster -o jsonpath='{.spec.domain}')
curl -fsS "https://sso.${DOMAIN}/realms/master/.well-known/openid-configuration"
```

Verify the service selector matches operator pods and the re-encrypt route uses valid service CA TLS. Restrict direct Keycloak service access to trusted infrastructure. Use an approved CA, not a TLS bypass.

### Step 5 — Validate

```bash
bash scripts/validate-pattern.sh
oc get applications.argoproj.io -A
oc -n datamesh get deployments,pods,pvc,route
oc -n keycloak get keycloak,pods,pvc,route
```

Review output, not just the exit code. The validator checks the expected 22 Data Mesh deployments, required ExternalSecrets, bound PVCs, MinIO warehouse and artifact buckets, REST catalog configuration, Keycloak readiness, Airflow database/import checks and the expected Argo applications for the selected deployment mode. It returns nonzero on a failed infrastructure check. Functional workflows are reported as SKIP until exercised separately. Use `bash scripts/validate-pattern.sh --core "$MESH_ADMIN_UUID"` for the optional browser-authenticated disposable Iceberg SQL test.

### Uninstall and reinstall

The native framework target is **only** for a native Data Mesh Pattern. Never use it for existing-hub integration (that would risk shared infrastructure). The ACM-local registration does not auto-prune or delete persistent data; removal needs a reviewed, Data Mesh-only lifecycle procedure.

For the native Pattern:

```bash
./pattern.sh make uninstall
```

Uninstall is experimental; confirm cluster-admin access, the exact target and ownership of all application namespaces before using it. Do not use this workflow on an ACM hub managing other clusters without reviewing its detach behavior. Monitor `oc get pattern -A`, GitOps applications, application namespaces and PVCs. A PV with reclaim policy `Retain` may survive uninstall; administrators must review those volumes and data disposition separately. Do not force-delete finalizers or remove shared operators or storage infrastructure. This procedure does not erase a previously retained disk. For an intentional fresh install, use a new recovery filename and verify the previous state is not reattached.

### Script organization

```text
scripts/
  bootstrap-openbao.sh     # Initialize/unseal/configure OpenBao
  configure-datamesh.py    # Keycloak + credentials + SSO + optional users
  validate-pattern.sh      # Preflight, infrastructure and optional SQL test
  lib/                     # Internal implementation; not separate install commands
```

The older deployment wrappers, one-off secret seeders and duplicate provisioning scripts are retired. The privileged integration logic remains on the administrator workstation; do not turn the OpenBao root token or Keycloak master administrator credentials into GitOps-managed Secrets or Jobs. Bucket initialization remains in the chart-managed MinIO sidecar. ACM-local registration is implemented as a framework Make target, with the internal helper under `scripts/lib/`. Native remote onboarding and scoped removal of an existing-hub integration still require runtime validation.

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
python3 scripts/configure-datamesh.py "$RECOVERY_FILE" --demo-users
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

**Implementation references:** `charts/all/datamesh/charts/jupyter/templates/hub-config.yaml` (OIDC, groups, KubeSpawner and token broker), `images/jupyter-singleuser/seed-workspace.py` (one-time sample initialization), `images/jupyter-singleuser/datamesh.py` (per-user connector), and `scripts/lib/provision-datamesh-users.py` (internal demonstration identity implementation).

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
bash scripts/validate-pattern.sh --core "$MESH_ADMIN_UUID"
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
- [ ] Confirm ACM-local placement, scoped Argo project reconciliation and no changes to the existing hub apps.
- [ ] Validate native hub/spoke reconciliation and secure per-region bootstrap before remote onboarding.
- [ ] Confirm fresh-cluster execution of the framework-native deployment, initialization, and PASS/FAIL/SKIP validator.

The current code remains a reference baseline; R15 adds existing-hub local placement and native hub/spoke configuration without claiming a validated multi-region release. Production HA, automatic unseal, immutable image/policy pinning, capacity benchmarking and full disaster recovery require further engineering. Initialization is interactive; fresh-cluster execution of the consolidated workflow and functional validation remain pending.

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
