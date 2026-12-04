#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Usage: never-published.sh <name>
#
# Prints <name> if npm has no version of it at all, not counting 0.0.0-stage:
# the registry creates that when a package's first version is staged, before
# anyone approves it. Fails if npm can't be reached, rather than reporting the
# package as never published. <name> must already be validated
# (needs-publish.sh does).

set -euo pipefail

# Tolerate empty invocations (e.g. xargs with no input).
if (($# == 0)); then
  exit 0
fi

script_path="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

published="$("$script_path/npm-view.sh" "$1" versions)"
if [[ -z "$(grep -vxF 0.0.0-stage <<<"$published" || true)" ]]; then
  echo "$1"
fi
