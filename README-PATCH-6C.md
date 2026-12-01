# Patch 6C — JupyterLab foundation
Single-user trusted test workspace, not multi-tenant. No public route by default. Existing image retained; verify Jupyter Server supports JUPYTER_TOKEN and CLI flags, and runs under arbitrary UID. No direct data store credentials injected. Trino OAuth and MLflow integration remain follow-up work.

1. Check image with `podman run --rm --entrypoint jupyter quay.io/jpaulraj_se_jboss/jupyter:1.6 lab --version` and `podman run --rm --entrypoint python quay.io/jpaulraj_se_jboss/jupyter:1.6 -c 'import pandas, pyarrow, trino, sqlalchemy, mlflow'`. Missing libraries require a rebuilt image.
2. Run `bash scripts/openbao-seed-jupyter.sh "$HOME/openbao-test-recovery.json"`.
3. Set only jupyter.enabled=true in parent values. Run helm lint and helm template on umbrella chart. Check existing PVC if any before changing storage class; never delete existing data.
4. Commit explicit files and push after review. Check ExternalSecret Ready, PVC Bound, deployment rollout and logs.
5. `oc port-forward -n datamesh svc/jupyter 8888:8888`. Open http://localhost:8888. Retrieve token locally with `oc get secret datamesh-jupyter -n datamesh -o jsonpath='{.data.token}' | base64 -d; echo`. Do not share token. Verify unauthenticated API request is rejected and authenticated notebook can save files under /workspace.
6. Restart deployment and verify notebook persists. Token rotation requires pod restart. Do not enable route before security review. Existing securityGroups in parent still contain usernames; verify UUID mapping separately.
