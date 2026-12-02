# Patch 7E.5 — staging candidate

This uses a JupyterHub access token with a dedicated Trino audience, not Keycloak token exchange. Hub stores encrypted auth state and serves the user's own token to the running notebook via HTTPS and its server API token. No passwords or refresh tokens enter notebooks. Trino validates issuer, audience, signature and subject; existing OPA group mapping remains. Browser OAuth2 remains configured. The token is a bearer credential accessible to code running as that user; this is not a sandbox against malicious notebook code. Do not use for unattended jobs; separate workload identities are needed.

## Deploy
1. Apply ZIP at repo root. Review diff. Back up Hub DB and preserve OpenBao crypt key. Seed once: `bash scripts/openbao-seed-jupyterhub-auth-state.sh "$HOME/openbao-test-recovery.json"`. CAS failure on repeat means inspect existing key, do not rotate.
2. Run `python3 scripts/provision-jupyterhub-trino-audience.py --sso-url https://sso.apps.ocp.7mwmt.sandbox5169.opentlc.com` with a fresh admin token. Existing mapper is not overwritten.
3. Build/push `podman build -t quay.io/jpaulraj_se_jboss/datamesh-jupyter-singleuser:7e5 images/jupyter-singleuser` then `podman push quay.io/jpaulraj_se_jboss/datamesh-jupyter-singleuser:7e5`.
4. Run helm lint/template on full umbrella with your existing global values. Commit and sync only after image and secrets ready. Check ESO SecretSynced, Hub and Trino rollout. Do not prune PVCs.
5. Log out/in to Hub and stop/start notebook server (not merely kernel) to populate auth state and load new image. Run `from datamesh import connect; c=connect().cursor(); c.execute("SELECT current_user, current_groups()"); print(c.fetchall())`.
6. Verify admin, fraud US/EU, mortgage, unauthorized, wrong audience and expired tokens, token renewal after expiry, and Trino browser login. Test cross-user server tokens and Hub restart. Broker rejects missing/mismatched server tokens; restart notebook if Hub loses in-memory spawner token. Refresh uses OAuthenticator refresh_user; if refresh fails or returns expired token, re-login required. No live validation performed. Concurrent Hub refresh and broker refresh may race with rotating refresh tokens; test before production. Verify network isolation and HTTPS route trust.

Rollback: revert commit, restore prior image via GitOps, stop/start notebook. Remove audience mapper only after rollback. Retain crypt key and PVCs. No database migration requested.
