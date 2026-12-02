# Patch 7E.4 — Standalone Jupyter retirement

Standalone deployment, service, route and ExternalSecret are disabled by parent values. The existing standalone PVC template is unchanged and remains rendered. Hub templates and user PVCs are unchanged. Subchart default remains enabled for backward compatibility.

Before applying, verify the standalone workspace has been backed up and no active sessions need it. Review git diff and Helm output; ensure the existing PVC and Hub resources remain rendered. Argo CD pruning must be enabled or the obsolete resources may remain. Review the prune list before syncing; do not prune any PVC. The standalone ExternalSecret's owned Kubernetes Secret may be garbage collected; OpenBao data is unchanged.

Rollback: set jupyter.standalone.enabled and jupyter.route.enabled to true in parent values and sync. The existing OpenBao token path must remain available. Rotate any previously exposed token before re-enabling the route.

No live cluster or Helm rendering validation performed during packaging. Based on Patch 7C.2 source and overlay plus Patch 7E.3 parent values. Review local changes before applying.
