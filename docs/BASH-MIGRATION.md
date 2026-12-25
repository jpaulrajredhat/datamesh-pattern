# DataMesh platform administration: Bash migration

Target branch: `feature/datamesh-security`. Source reference: the available R15
DataMesh snapshot; the two uploaded configuration Python files were checked
byte-for-byte against that snapshot. This is a reviewable Git patch, not a
change to your live cluster.

## Phase 1 — shared safety and OpenBao

Use system Bash (3.2+), oc, jq, OpenSSL, curl, git and Helm. No Python or pip is
required for the new platform entry points; Ansible/framework internals and
workload application code are not rewritten. Use an admin workstation with
trusted ingress CA and a private recovery directory (0700), recovery JSON
(0600), and existing .cluster-id binding. The public scripts confirm cluster
domain, pin a private kubeconfig and enforce installation ownership. Avoid
running concurrent configuration sessions.

## Phase 2 — base credentials and Keycloak

`configure-datamesh.sh` uses CAS-create for base credentials, verifies ESO
values, seeds Keycloak PostgreSQL before waiting for the database, and uses a
TLS-verified Keycloak REST session. It preserves the realm, existing client
secrets, callback checks, audience mappers, group-sync permissions, optional
demo user membership rules and existing MinIO setup. Do not use `curl -k`.
Use --ca-file to trust an enterprise ingress CA; direct connection is used,
so review routing if the workstation requires a proxy.

## Phase 3 — OPAL

Review both parent and subchart image pins. Preserve your policy branch
override. Commit/publish the chart and scripts via normal GitOps, then sync
Argo. Use the existing installation's bound recovery file. OPAL remains
authenticated; see charts/all/datamesh/OPAL-INTEGRATION.md.

## Phase 4 — validation and cutover

From a clean checkout:
```bash
git switch feature/datamesh-security
git status --short
git apply --check /path/datamesh-bash-security.patch
git apply /path/datamesh-bash-security.patch
bash tests/bash/test-admin.sh
helm lint charts/all/datamesh/charts/opal
helm template datamesh charts/all/datamesh -n datamesh \
  -f values-global.yaml -f variants/standalone/values-standalone.yaml \
  --set-string global.localClusterDomain=apps.example.invalid > /tmp/datamesh-rendered.yaml
git diff --check
git status --short
```
Review rendered OPAL Deployment images, Secret refs, and ExternalSecrets.
Commit only reviewed sources; publish to the Git remote yourself. Verify the
Argo Application's target revision before sync. For existing clusters, do
not reinitialize OpenBao. After Argo deploys new ExternalSecrets:
```bash
./scripts/configure-datamesh.sh "$RECOVERY_FILE" --opal-only
./scripts/validate-pattern.sh
oc get deploy opal-server opal-client -n datamesh
oc get externalsecret datamesh-opal-server datamesh-opal-client -n datamesh
```
For new installations after native Validated Pattern deployment:
```bash
./scripts/bootstrap-openbao.sh "$RECOVERY_FILE"
./scripts/configure-datamesh.sh "$RECOVERY_FILE" --ca-file /path/ingress-ca.pem
./scripts/validate-pattern.sh
```
Omit --ca-file when the ingress certificate is already trusted. Add
--demo-users only for disposable validation accounts. Existing ACM hub uses
make datamesh-acm-preflight / make datamesh-acm-deploy on R15.

## Rollback and removal gate

The Python originals are retained but no longer invoked by the new Bash
administration path. This is deliberate during the phased cutover: existing
Python unit tests and rollback reference are retained. Do not run both
installers concurrently. Remove legacy Python admin sources only after fresh
and existing-cluster parity tests, plus ACM registration if used. To roll back
the source, revert the reviewed Git change as a unit; do not delete or
overwrite OpenBao secrets, Kubernetes Secrets, database PVCs or recovery
material. Rolling back to the original OPAL manifests restores the known
authentication startup failure with the pinned images. Prefer a forward fix.
If a CAS conflict, mismatched credential, or partial failure occurs, stop,
review the cluster and rerun. Never manually replace shared DB credentials.

## What is and is not verified

Offline Bash tests run without any oc command against an actual cluster.
They cover syntax, recovery/file binding, native Pattern ownership, CAS
credential creation/reuse and mismatch refusal, ESO comparison, SSO merge,
JWT expiry parsing, RSA encoding, manifest separation/pins, and a mocked Keycloak refresh/404 exchange.
Helm lint/render, shellcheck, actual OPAL /token behavior, complete Keycloak
API interactions, Argo sync, policy and Trino decisions require target
environment verification (not executed in this workspace).
The pinned images match the reported digests but their architecture and
runtime compatibility must be verified. Existing R15-specific ACM
registration code is migrated but has not been exercised against a live ACM
hub. No scheduler or automatic key rotation is included. Bootstrap continues
to consume the existing root token via stdin, as in the prior implementation;
review use of a more restricted provisioning identity as a future hardening
step.
