# OPAL authentication in DataMesh

The existing umbrella chart deploys OPAL server and client with embedded OPA.
The parent and subchart image values are pinned to the previously observed
cluster image digests. Preserve the configured policy repository and branch.
No direct Helm upgrade of an Argo-managed application is required.

1. Review and publish the Bash administration patch on the tracked branch.
2. Confirm the Argo Application uses that revision; sync through the normal
   Validated Pattern process. OPAL may temporarily show missing Secrets.
3. Run `./scripts/configure-datamesh.sh "$RECOVERY_FILE" --opal-only` on an
   existing installation. On new installations run normal configuration.
4. Run `./scripts/validate-pattern.sh`. Verify actual policy decisions through
   Trino as permitted and denied users. TCP readiness is not policy readiness.

The server JWT RSA signing keypair, master token and Git webhook secret are
stored in OpenBao KV v2 `secret/datamesh/opal-server`. The client receives
only the public key and a server-issued client JWT via
`secret/datamesh/opal-client`. ESO synchronizes separate Kubernetes Secrets.
The public key format is explicitly PEM and signing is RS256. The default
server and client authentication refusal remains enabled.

The provisioner requests a 30-day token through a loopback-only Kubernetes
port-forward, verifies unauthenticated requests are denied, and verifies the
client JWT against the server before persisting it. Running the same command
weekly renews a token with less than ten days remaining; it never rotates
the server keys. **Schedule the weekly run operationally; no scheduler is
included.** Recovery requires the original bound private recovery file and
interactive confirmation. The script checks the client's running token hash;
it restarts only the client when needed, not Trino or other DataMesh services.
A single client replica may be briefly unavailable during renewal.

The OPAL client/server service connection and embedded OPA endpoint retain the
existing internal HTTP configuration. OPAL API authentication does not provide
transport encryption or authenticate OPA's policy decision endpoints: restrict
access with namespace/network controls, and consider service TLS/mTLS before
production. No external route for OPAL is created by this patch. OpenBao's
existing namespace-wide ESO role is reused; it is not per-workload isolation.

Review current upstream behavior:
- https://docs.opal.ac/getting-started/running-opal/as-python-package/secure-mode-setup/
- https://docs.opal.ac/getting-started/running-opal/run-opal-client/obtain-jwt-token/
- https://docs.opal.ac/getting-started/configuration/

Validate OPA allow, row filters, column masks and expected Trino JSON results.
The exact pinned images must still be tested on OpenShift; this patch was
not deployed to a cluster.
