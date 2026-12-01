#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
file=${1:?Specify an absolute secure recovery file path outside the repository}
[[ "$file" = /* ]] || { echo 'Use an absolute recovery path' >&2; exit 1; }
export TARGET_ORIGIN=${TARGET_ORIGIN:-gitops}
./pattern.sh make operator-deploy
bash scripts/openbao-bootstrap.sh "$file"
bash scripts/openbao-configure.sh "$file"
bash scripts/verify-openbao-eso.sh
