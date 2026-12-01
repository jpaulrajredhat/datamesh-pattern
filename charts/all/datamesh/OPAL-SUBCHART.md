# OPAL subchart integration

This chart now includes `charts/opal/` as a Helm dependency, controlled by `opal.enabled`.
The original umbrella-level OPAL templates were removed to prevent duplicate resources.

Git policy source: https://github.com/jpaulrajredhat/opa-policies.git (main).
The OPAL resources deploy in the same namespace as the umbrella release (`datamesh`).
Trino OPA endpoints point to `opal-client.datamesh.svc.cluster.local:8181`.

## Validate and deploy

```bash
cd datamesh-chart
helm dependency update .
helm lint .
helm template datamesh . -n datamesh --set opal.enabled=true > /tmp/datamesh-rendered.yaml
helm upgrade datamesh . -n datamesh --reuse-values --set opal.enabled=true --wait --timeout 10m
oc get pods,svc -n datamesh | grep opal
```

IMPORTANT: OPAL container images, OpenShift SCC compatibility, Git policy synchronization, and OPA policy response schemas have NOT been runtime-tested. Verify before enabling enforcement in production. If the release currently owns OPAL resources from previous umbrella-level templates, verify Helm upgrade migration carefully.
