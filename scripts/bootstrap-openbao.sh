#!/usr/bin/env bash
# Public entry point. Does not deploy infrastructure.
set -euo pipefail
set +x
umask 077
if [[ ${1:-} == --help || ${1:-} == -h ]]; then
  echo 'Usage: bootstrap-openbao.sh /absolute/private/recovery.json'
  exit 0
fi
for cmd in oc jq python3; do
  command -v "$cmd" >/dev/null || { echo "Missing dependency: $cmd" >&2; exit 1; }
done
DIR="$(cd "$(dirname "$0")" && pwd)"
exec python3 "$DIR/lib/bootstrap_openbao.py" "$@"
