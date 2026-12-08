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
# Fails for any other package manager.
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
    echo "::error::Unsupported packageManager '$name' in $package_json. Supported: yarn, pnpm."
    exit 1
    ;;
esac
