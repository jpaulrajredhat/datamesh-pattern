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

### Platform and data flow

```mermaid
flowchart TB
  U[Analysts and data scientists]
  subgraph OCP[Red Hat OpenShift]
    KC[Keycloak SSO]
    J[JupyterHub and user notebooks]
    S[Superset]
    A[Airflow]
    D[dbt REST API]
    T[Trino coordinator and worker]
    H[Iceberg REST Catalog]
    C[(Catalog PostgreSQL)]
    P[(PostgreSQL domain data)]
    M[(MinIO object storage)]
    L[MLflow]
    Z[Marquez lineage]
    O[OPA via OPAL]
    V[(Persistent volumes)]
    U --> J & S & KC
    J --> T & L
    S --> T
    A --> D & M & Z
    D -. configured SQL target .-> T
    T --> P & H & M
    H --> M & C
    T --> O
    L --> M
    J --> V
    P --> V
    M --> V
  end
  SRC[Synthetic mortgage and fraud data] --> A
```

Arrows describe intended integration paths; they do not assert that every workflow has been exercised on a fresh cluster. Application databases are separate from domain PostgreSQL data. Iceberg REST Catalog uses JDBC PostgreSQL for catalog state; MinIO stores Iceberg metadata files and data. The catalog uses the existing image `quay.io/jpaulraj_se_jboss/iceberg-rest-catalog-postgres:1.2`. The REST service is internal and restricted to Trino pods. Fresh-cluster deployment only; existing Hive tables are not migrated.

### Identity, secrets and policy

```mermaid
flowchart LR
  User[User] --> KC[Keycloak data-product-hub realm]
  KC -->|OIDC| Hub[JupyterHub]
  KC -->|OIDC| UI[Application browser SSO]
  Hub -->|Per-user JWT| Trino[Trino]
  KC -->|Group membership API| Sync[Trino group sync]
  Sync --> Trino
  Repo[OPA policy Git repository] --> OPAL[OPAL server and client]
  OPAL --> OPA[OPA]
  Trino -->|Authorization and filters| OPA
  Bao[OpenBao KV v2] --> ESO[External Secrets Operator]
  ESO --> K8s[Kubernetes Secrets]
  K8s --> KC & Hub & Trino & UI
```

Trino is the query enforcement point. Browser SSO does not automatically enforce per-user authorization on every internal application API. Superset datasource credentials and MLflow/Marquez internal access require separate security review. Database network isolation is enabled in the pattern; broader service and notebook isolation are not assumed.

### GitOps deployment

```mermaid
flowchart TD
  Git[Pattern repository and environment values] --> VP[Validated Patterns Operator]
  VP --> Argo[Argo CD cluster group]
  Argo --> OLM[OLM subscriptions]
  OLM --> RHBK[RHBK Operator and CRD]
  OLM --> ESO[External Secrets Operator]
  Argo --> Bao[OpenBao chart]
  Argo --> Cred[SecretStore and ExternalSecret charts]
  Argo --> KC[Keycloak infrastructure chart]
  RHBK --> KC
  Argo --> DM[Data Mesh umbrella chart]
  Admin[Secure bootstrap and configuration scripts] --> Bao & KC & Cred
  Cred --> DM
```

GitOps owns declarative infrastructure. Secure initialization and identity configuration remain explicit administrator stages. Independent Argo applications may reconcile concurrently; the diagram is not a guarantee of cross-application sync ordering.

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
| `charts/all/datamesh/values.yaml` | Effective application defaults |
| `charts/all/keycloak/` | Keycloak CR, PostgreSQL, service CA TLS and route (7G.5) |
| `charts/all/keycloak-credentials/` | Keycloak ExternalSecrets |
| `charts/all/openbao/`, `charts/all/openbao-config/` | Secret backend and Kubernetes integration |
| `scripts/` | Deployment, credential provisioning and validation |

The RHBK operator subscription is already declared under `clusterGroup.subscriptions.rhbk` in the standalone values (`rhbk-operator`, namespace `keycloak`, channel `stable-v26.4`). ESO uses `stable-v1`. Do not install duplicate operators manually.

The umbrella chart retains MinIO at **50Gi** by default (`minio.persistence.size`). The Keycloak chart defaults to 50Gi PostgreSQL storage. Keep existing defaults and set environment-specific overrides in the effective GitOps values for real deployments. Never attempt to shrink a bound PVC. The old lab's manually expanded 100Gi MinIO PVC is a known temporary drift, not a new default.

OPAL policy repository is `https://github.com/jpaulrajredhat/opa-policies.git`, with effective branch `feature/datamesh-security` in the umbrella chart. Verify this branch contains the reviewed policies before deployment; pin reviewed revisions for production.

## 5. Fresh cluster installation

### Interactive installer (7G.7)

After committing and pushing all patches, use a new cluster with adequate node storage:

```bash
mkdir -p "$HOME/.datamesh-recovery"
chmod 700 "$HOME/.datamesh-recovery"
TARGET_ORIGIN=gitops bash scripts/install-datamesh.sh --install \
  "$HOME/.datamesh-recovery/new-cluster.json" --demo-users
```

Use a unique recovery filename per cluster. The installer confirms the target domain, submits GitOps bootstrap, waits for CRDs, initializes OpenBao if necessary, prompts for manual unseal, provisions Keycloak and application credentials, and runs infrastructure validation. Keycloak admin credentials and demo-user passwords remain interactive. Supply `--ca-file /absolute/path/ca.pem` for a trusted custom CA. If bootstrap was submitted and subsequent stages fail, resolve the error and rerun with `--resume` and the same recovery file. Never reuse recovery material across clusters. No automatic pruning or Hive data migration is performed. The staged instructions below remain available for troubleshooting.


This procedure assumes the final source plus **7G.4 configuration consolidation** and **7G.5 Keycloak infrastructure** patches have been applied and committed. The optional 7G.4 lightweight notebook patch is not required. Apply the complete 7G.6 Iceberg REST git patch (including file renames/deletions) and 7G.7 orchestration patch. The interactive installer below wraps the staged workflow.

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

Verify the service selector matches actual operator pods and that the route uses valid service CA TLS. Use an approved CA bundle where necessary; never bypass TLS verification. Obtain the operator-generated initial admin credentials privately (check the actual `keycloak-initial-admin` Secret and keys). Change temporary credentials according to organizational policy.

### Step 5 — Configure Data Mesh applications

```bash
python3 scripts/configure-datamesh.py "$RECOVERY_FILE"
```

For a disposable demo cluster only, use `--demo-users` to provision test users, or run the user provisioning script separately. The runner supports `--ca-file /path/to/ca.pem` for its relevant HTTPS calls. Enter the target domain and administrator credentials when prompted. Do not continue after a cancelled or failed stage.

The runner configures OpenBao/ESO, application credentials, the `data-product-hub` realm and Trino group synchronization, MLflow MinIO bucket policy and five application SSO clients. Existing realm configuration is not overwritten. Rerun only after resolving failed stages; do not reset secrets blindly.

### Step 6 — Validate infrastructure

```bash
bash scripts/validate-pattern.sh
oc get applications.argoproj.io -A
oc -n datamesh get deployments,pods,pvc,route
oc -n keycloak get keycloak,pods,pvc,route
```

Review output, not just the exit code. The current validator checks cluster conditions, secret readiness, rollout status, Airflow DB and import output, and MinIO artifact bucket access. It does not enforce every GitOps status or complete functional test. On a fresh cluster require expected applications Synced/Healthy and all required PVCs Bound. An unused standalone Jupyter PVC may remain Pending with WaitForFirstConsumer storage.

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

| User | Expected direct group | Test |
|---|---|---|
| mesh-admin | `/datamesh-admin` | Authorized administrative queries |
| mortgage-user | `/mortgage` | Mortgage data access; unrelated domain denied |
| fraud-na-user | `/fraud/NA` | NA rows only, sensitive fields masked |
| fraud-eu-user | `/fraud/EU` | EU rows only, sensitive fields masked |
| fraud-apac-user | `/fraud/APAC` | APAC rows only, sensitive fields masked |
| unauthorized-user | None | Protected queries denied |

Use separate browser sessions. Verify direct memberships and effective inherited roles; unexpected parent `/fraud` memberships must be reviewed. Do not assume user creation alone proves authorization. Test identities and passwords are not production credentials.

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

Expect only the permitted region and zero non-null masked fields for regional users under the intended policy. Use synthetic fixtures for all three regions, including APAC, so empty results do not falsely pass. Verify unauthorized queries fail and underlying source tables cannot bypass filters. Check token renewal, user identity isolation and notebook persistence across stop/start. Verify Iceberg read/write using a disposable authorized schema/table; remove only test objects afterward.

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

Earlier lab evidence: 22 Data Mesh deployment rollouts successful, 19 ExternalSecrets ready, seven existing Argo applications Healthy, Airflow DB connected and no reported DAG import errors. One MinIO PVC drift remained. The existing Keycloak instance was manually provisioned, so these results do not validate the new Keycloak infrastructure chart. Jupyter notebook spawning was blocked by node disk pressure.

Before declaring a release complete:

- [ ] Render and validate the full pattern and new Keycloak chart against the target CRDs.
- [ ] Deploy from a clean cluster without manually installing Keycloak.
- [ ] Verify startup dependencies and rerun configuration safely after interruption.
- [ ] Confirm all expected GitOps applications are Synced and Healthy.
- [ ] Pass browser SSO, notebook, Trino/Iceberg, regional authorization and masking tests.
- [ ] Pass Airflow execution, lineage, Superset and MLflow artifact tests.
- [ ] Review internal API authorization, TLS, network isolation, backup and recovery.
- [ ] Complete 7G.6 orchestration, including single confirmation, fail-fast stages and PASS/FAIL/SKIP reporting.

The current code is a single-instance reference baseline. Production HA, automatic unseal, immutable image/policy pinning, capacity benchmarking and full disaster recovery require further engineering. The installer is interactive; fresh-cluster execution and functional validation remain pending.

## 10. References

- [Validated Patterns — Multicloud GitOps](https://validatedpatterns.io/patterns/multicloud-gitops/)
- [OpenBao documentation](https://openbao.org/docs/)
- [Keycloak Operator documentation](https://www.keycloak.org/operator/installation)
- [Trino documentation](https://trino.io/docs/current/)

See the repository `LICENSE` for licensing terms. Historical patch notes may be retained for development history; this README is the consolidated deployment entry point.
