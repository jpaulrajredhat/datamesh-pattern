#!/usr/bin/env bash
# Run from a trusted administrator workstation; no credentials enter Git or Kubernetes Secrets.
set -euo pipefail
umask 077
ns=${OPENBAO_NAMESPACE:-openbao}
file=${1:?Usage: openbao-bootstrap.sh /secure/path/recovery.json}
command -v jq >/dev/null
command -v oc >/dev/null
bao() { oc -n "$ns" exec openbao-0 -- bao "$@"; }
status() {
  local rc=0
  state=$(bao status -format=json 2>/dev/null) || rc=$?
  [[ $rc == 0 || $rc == 2 ]] && jq -e 'has("initialized") and has("sealed")' <<<"$state" >/dev/null
}
for ((i=0;i<120;i++)); do
  if status; then break; fi
  sleep 5
done
status || { echo 'OpenBao API not reachable' >&2; exit 1; }
if [[ $(jq -r .initialized <<<"$state") == false ]]; then
  [[ ! -e "$file" && ! -L "$file" ]] || { echo 'Recovery path already exists; refusing initialization' >&2; exit 1; }
  # Reserve the destination before the irreversible initialization call.
  (set -o noclobber; : > "$file")
  if ! bao operator init -key-shares=3 -key-threshold=2 -format=json > "$file"; then
    echo 'Initialization uncertain. Preserve recovery file and inspect status; do not retry blindly.' >&2; exit 1
  fi
  jq -e '(.unseal_keys_b64|length)==3 and (.root_token|length)>0' "$file" >/dev/null || { echo 'Invalid recovery output; preserve file and investigate' >&2; exit 1; }
  echo 'Initialized. Securely back up recovery material before proceeding.'
else
  # Existing cluster: do not attempt an unseal or configuration without recovery material.
  [[ -f "$file" && ! -L "$file" ]] || { echo 'Existing OpenBao requires its original private recovery JSON.' >&2; exit 1; }
  jq -e '(.root_token|strings|length)>0 and (.unseal_keys_b64|length)==3' "$file" >/dev/null || {
    echo 'Existing recovery JSON is incomplete; do not reinitialize.' >&2; exit 1
  }
  echo 'Already initialized; existing data preserved.'
fi
status || exit 1
if [[ $(jq -r .sealed <<<"$state") == true ]]; then
  echo 'OpenBao is sealed. Two distinct shares are required; use interactive unseal.'
  exit 2
fi
oc -n "$ns" wait --for=condition=Ready pod/openbao-0 --timeout=120s
