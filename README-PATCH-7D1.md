# MLflow authenticated Route
Apply from repository root. No raw MLflow Route. Existing auth-proxy template and route guard retained. The archive already had no duplicate route.yaml; remove that untracked file locally if still present.

1. Run `python3 scripts/provision-keycloak-mlflow.py --sso-url https://sso.apps.ocp.7mwmt.sandbox5169.opentlc.com --route-url https://mlflow-datamesh.apps.ocp.7mwmt.sandbox5169.opentlc.com` with master admin token. Existing client is not overwritten; review its callback, PKCE, groups mapper and audience manually if present. Admin user needs email and /datamesh-admin membership.
2. Run `bash scripts/openbao-seed-mlflow-oauth.sh "$HOME/openbao-test-recovery.json"`. Create-only CAS; existing secret is not overwritten. OpenBao must be unsealed.
3. Run helm lint and helm template with values-global.yaml, variants/standalone/values-standalone.yaml and overrides/values-AWS.yaml, plus `--set global.localClusterDomain=apps.ocp.7mwmt.sandbox5169.opentlc.com`. Check rendered Route targets mlflow-auth-proxy. Commit only patch files, push and sync without prune.
4. `oc get externalsecret datamesh-mlflow-oauth -n datamesh`; `oc rollout status deployment/mlflow-auth-proxy -n datamesh`; `oc get route mlflow -n datamesh`. Verify unauthenticated redirect, admin login and non-admin denial, and existing notebook tracking.

TLS verification remains enabled. If issuer trust fails, install the trusted CA rather than disabling verification. Gateway admission is not experiment-level authorization; raw internal tracking API remains reachable. Do not use sensitive data until internal authorization and network isolation are implemented. Helm executable unavailable in build environment; cluster tests pending.
