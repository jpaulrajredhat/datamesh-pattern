# OpenBao isolated SNO bootstrap test

This patch temporarily replaces the standalone variant with an OpenBao-only application. Do not apply it to an existing active pattern: removing applications can cause Argo CD pruning. Use a fresh test cluster or isolated pattern. It does not migrate application credentials, install Keycloak or configure ESO. Single replica, file storage and HTTP are for isolated testing only; no production credentials. Image tag is a proposed pin, not verified against a registry. Restricted SCC and PVC permissions require live testing.

1. Extract over a clean feature branch. Inspect changes. Run `helm lint charts/all/openbao` and `helm template openbao charts/all/openbao -n openbao`.
2. Run `./pattern.sh make validate-prereq` and `./pattern.sh make validate-schema`. Resolve API errors before continuing.
3. Review entire Git diff and remove existing real credentials from tracked source before pushing. Push the branch via origin. Set `TARGET_ORIGIN=gitops` and run `./pattern.sh make operator-deploy` (not install or load-secrets).
4. Check `oc -n openbao get pods,pvc,svc`. Wait for pod Running (not Ready until unsealed). Check logs if needed.
5. Run `bash scripts/openbao-init.sh "$HOME/openbao-test-recovery.json"` only on a new instance. If it fails, inspect status and preserve any recovery output; never blindly retry initialization.
6. Run `oc -n openbao exec -it openbao-0 -- bao operator unseal` twice, entering different shares from the recovery file at the prompts. Then `oc -n openbao exec openbao-0 -- bao status` and `oc -n openbao rollout status statefulset/openbao`.
7. Run `oc -n openbao exec -it openbao-0 -- sh`, then `bao login` (enter root token at prompt), `bao secrets enable -path=secret kv-v2`, `bao kv put secret/datamesh/bootstrap probe=ok`, `bao kv get -field=probe secret/datamesh/bootstrap`, `bao logout` if supported, and exit. Use only dummy data. Root login may cache a token in the container; remove the token helper file if created.
8. Confirm persistence by restarting the pod only on the test cluster, unsealing again, and reading the dummy value. Manual unseal is required after restart.

Do not use standard Vault secret loader. This test verifies framework deployment and basic OpenBao KV operation only. Restore the original standalone variant before integrating other components; do not do so on a live cluster without reviewing Argo pruning and missing charts.
