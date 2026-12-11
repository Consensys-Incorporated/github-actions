#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Prints the package manager and lockfile of a project, from the
# `packageManager` field of its package.json, on one line:
#
#   yarn yarn.lock
#   pnpm pnpm-lock.yaml
#
# Yarn without the field, or without a package.json, as before pnpm support.
# Fails for any other package manager, with the error on stderr. The name in
# the error is reduced to [A-Za-z0-9._-]: it comes from the repository, and a
# newline in it could inject a workflow command.
#
# Usage: detect-package-manager.sh [path/to/package.json]

set -euo pipefail

package_json="${1:-}"

name=""
if [[ -n "$package_json" && -s "$package_json" ]]; then
  name="$(jq -r '.packageManager // "" | if type == "string" then (split("@")[0] // "") else "" end' "$package_json")"
fi

case "$name" in
  "" | yarn)
    echo 'yarn yarn.lock'
    ;;
  pnpm)
    echo 'pnpm pnpm-lock.yaml'
    ;;
  *)
    safe_name="$(printf '%s' "$name" | tr -cd 'A-Za-z0-9._-')"
    echo "::error::Unsupported packageManager '$safe_name' in package.json. Supported: yarn, pnpm." >&2
    exit 1
    ;;
esac
