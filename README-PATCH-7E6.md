# Patch 7E.6 — MinIO external access

Enables existing API and console Routes through parent Helm values.
Both existing templates use edge TLS and Redirect. Internal S3_URL,
deployment, storage and credentials are unchanged.

Before applying, review public exposure and use a dedicated bucket-restricted
pipeline identity (not the existing root credentials). This patch does not
provision that identity.

Run helm lint charts/all/datamesh and helm template datamesh charts/all/datamesh
--namespace datamesh. Review both Routes and confirm target ports 9000 and 9001.
Commit and push through the existing GitOps workflow.

Verify:
    oc get route minio-api minio-console -n datamesh
    oc get svc minio -n datamesh
    oc get pvc minio-pvc -n datamesh

Use the HTTPS minio-api host as GitHub S3_URL. Configure S3 path-style addressing
if necessary. Do not change the internal S3_URL in OpenBao. Test with a restricted
pipeline identity and an approved bucket. Disable either route independently
by setting its corresponding route flag to false and synchronizing with pruning.

Validation: YAML parsed and semantic comparison confirms only route flags added.
Helm rendering and live cluster testing are not performed.
