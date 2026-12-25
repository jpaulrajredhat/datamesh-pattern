#!/usr/bin/env bash
set -euo pipefail
set +x
umask 077
REPO=$(cd -P "$(dirname "$0")/.." && pwd)
source "$REPO/scripts/lib/cluster-session.sh"
case "${1:-}" in --help|-h) echo 'Usage: bootstrap-openbao.sh /absolute/private/recovery.json'; exit 0;; esac
[[ $# == 1 ]] || die 'Supply recovery path'
pin_cluster
require_pattern
recovery_path "$1" yes
wait_resource openbao pod/openbao-0
rc=0
bash "$REPO/scripts/lib/openbao-bootstrap.sh" "$RECOVERY" || rc=$?
for attempt in 1 2 3; do
  [[ "$rc" == 2 ]] || break
  log 'Enter a distinct unseal share interactively.'
  oc -n openbao exec -it openbao-0 -- bao operator unseal
  rc=0
  bash "$REPO/scripts/lib/openbao-bootstrap.sh" "$RECOVERY" || rc=$?
done
[[ "$rc" == 0 ]] || die 'Bootstrap incomplete; preserve recovery file'
recovery_path "$RECOVERY"
require_unsealed
bash "$REPO/scripts/lib/openbao-configure.sh" "$RECOVERY"
log 'PASS: OpenBao ready. Next: scripts/configure-datamesh.sh with same recovery file.'
