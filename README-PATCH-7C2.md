# Patch 7C.2 — Helm-managed notebook initialization

Review the eight allowlisted notebooks in the base image for credentials, private data and outputs before publishing the new image. No live PVC is copied. The existing empty llm.ipynb may remain empty. The base image must contain the listed files under /home/jovyan/work; build fails if any are missing.

Build and publish before committing Helm changes:

```sh
podman build --platform linux/amd64 -t quay.io/jpaulraj_se_jboss/datamesh-jupyter-singleuser:7c2 images/jupyter-singleuser
podman push quay.io/jpaulraj_se_jboss/datamesh-jupyter-singleuser:7c2
helm lint charts/all/datamesh
helm template datamesh charts/all/datamesh --namespace datamesh > /tmp/datamesh-rendered.yaml
git diff --check
```

Ensure the registry is accessible to the cluster. Commit and push to the tracked GitOps branch. The existing config checksum triggers a Hub rollout. Wait for rollout, then stop/start a personal server. Existing files are preserved, missing samples are copied once, and `.datamesh-samples-v1` prevents subsequent reseeding. Existing running pods are not modified until respawn. Test a new authorized user and stop/start persistence. Inspect `oc logs -n datamesh <notebook-pod> -c seed-workspace`.

Disable via `jupyter.hub.workspaceInitialization.enabled: false` in umbrella values. Roll back by reverting the commit (or disabling initialization and restoring notebookImage to :7c). Do not delete PVCs. No changes to SSO, OpenBao, RBAC or standalone Jupyter. No new SCC permissions. Helm rendering and OpenShift integration must be tested on target; local Python tests cover copy/no-overwrite/marker only.
