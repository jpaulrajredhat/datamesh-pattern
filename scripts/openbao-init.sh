#!/usr/bin/env bash
set -euo pipefail
umask 077
file=${1:?Specify a secure recovery file outside the repository}
[[ ! -e "$file" ]] || { echo 'Recovery file already exists; refusing to overwrite' >&2; exit 1; }
# Initialization is intentionally manual; never store recovery material in Git.
(set -o noclobber; oc -n openbao exec openbao-0 -- bao operator init -key-shares=3 -key-threshold=2 -format=json > "$file")
echo 'Store the recovery file securely. Unseal using two distinct shares.'
