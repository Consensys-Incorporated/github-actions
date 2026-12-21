#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Test helper. Checks that a fixture's dependencies are installed in the
# workspace, whether by an install or from the cache.
#
# Usage: assert-installed.sh yarn|pnpm [true|false]
#
#   The second argument, Yarn only, is whether the fixture's allowed install
#   script must have run (default true). The pnpm fixture has none.

set -euo pipefail

package_manager="$1"
allow_scripts_ran="${2:-true}"

cd "$GITHUB_WORKSPACE"
case "$package_manager" in
  yarn)
    test -d node_modules/@lavamoat/allow-scripts
    if [[ "$allow_scripts_ran" == "true" ]]; then
      test -f .allow-scripts-ran
    else
      test ! -e .allow-scripts-ran
    fi
    ;;
  pnpm)
    # The root links the workspace package, whose own node_modules links its
    # dependency into node_modules/.pnpm. Both must resolve.
    test -L node_modules/a
    node -e 'require(require.resolve("is-number", { paths: ["packages/a"] }))'
    ;;
  *)
    echo "::error::Unknown package manager: $package_manager"
    exit 1
    ;;
esac
