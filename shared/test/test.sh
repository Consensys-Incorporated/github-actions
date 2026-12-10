#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Tests for the shared scripts.
#
# Usage: shared/test/test.sh

set -euo pipefail

SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")/../scripts" && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/shared-test.XXXXXX")"
FAILURES="$WORK/failures"
: >"$FAILURES"

fail() {
  echo "not ok - $1"
  shift
  for line in "$@"; do echo "    $line"; done
  echo "x" >>"$FAILURES"
}

pass() {
  echo "ok - $1"
}

# expect <name> <expected> <actual>
expect() {
  if [[ "$3" == "$2" ]]; then
    pass "$1"
  else
    fail "$1" "expected: $(printf '%q' "$2")" "got:      $(printf '%q' "$3")"
  fi
}

# --- detect-package-manager.sh -----------------------------------------------

test_detect_package_manager() {
  local file="$WORK/package.json" json
  while IFS='|' read -r expected json; do
    printf '%s' "$json" >"$file"
    expect "detect-package-manager.sh: $json" "$expected" "$("$SCRIPTS/detect-package-manager.sh" "$file")"
  done <<'EOF'
yarn yarn.lock|{"packageManager":"yarn@4.19.0"}
pnpm pnpm-lock.yaml|{"packageManager":"pnpm@12.26.0"}
pnpm pnpm-lock.yaml|{"packageManager":"pnpm@12.26.0+sha512.abc"}
yarn yarn.lock|{}
yarn yarn.lock|{"packageManager":""}
EOF
  expect "detect-package-manager.sh: no argument" "yarn yarn.lock" "$("$SCRIPTS/detect-package-manager.sh")"
  expect "detect-package-manager.sh: missing file" "yarn yarn.lock" "$("$SCRIPTS/detect-package-manager.sh" /nonexistent)"

  echo '{"packageManager":"npm@11.0.0"}' >"$file"
  if "$SCRIPTS/detect-package-manager.sh" "$file" >/dev/null; then
    fail "detect-package-manager.sh: npm fails"
  else
    pass "detect-package-manager.sh: npm fails"
  fi
}

test_detect_package_manager

count="$(wc -l <"$FAILURES" | tr -d ' ')"
if ((count > 0)); then
  echo "$count failure(s)"
  exit 1
fi
echo "All tests passed."
