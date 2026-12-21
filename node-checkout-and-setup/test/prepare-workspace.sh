#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Test helper. Copies a fixture into the workspace root and commits it, so
# the action finds a checked-out workspace (and does not check out itself).
# The caller's checkout of this repository stays in a subdirectory.
#
# Usage: prepare-workspace.sh [--pnpm] [--unique-lockfile]
#
#   --pnpm             Use the pnpm fixture instead of the Yarn one.
#   --unique-lockfile  Make the lockfile unique to this workflow run, so the
#                      node_modules cache key is unique to the run. Jobs of
#                      one run share the key; "Re-run all jobs" reuses it.
#                      Yarn: rename the fixture's workspace package, in
#                      package.json and yarn.lock. pnpm: append a comment to
#                      pnpm-lock.yaml, which a frozen install accepts.

set -euo pipefail

pnpm="false"
unique_lockfile="false"
for arg in "$@"; do
  case "$arg" in
    --pnpm) pnpm="true" ;;
    --unique-lockfile) unique_lockfile="true" ;;
    *)
      echo "::error::Unknown argument: $arg"
      exit 1
      ;;
  esac
done

fixture_name="test-fixture"
if [[ "$pnpm" == "true" ]]; then
  fixture_name="test-fixture-pnpm"
fi
fixture="$(cd "$(dirname "${BASH_SOURCE[0]}")/../$fixture_name" && pwd)"
cd "$GITHUB_WORKSPACE"
cp -a "$fixture/." .

if [[ "$unique_lockfile" == "true" && "$pnpm" == "true" ]]; then
  echo "# run ${GITHUB_RUN_ID}" >>pnpm-lock.yaml
elif [[ "$unique_lockfile" == "true" ]]; then
  name="a-run-${GITHUB_RUN_ID}"
  jq --arg name "$name" '.name = $name' packages/a/package.json >packages/a/package.json.tmp
  mv packages/a/package.json.tmp packages/a/package.json
  sed -i "s|\"a@workspace:packages/a\"|\"${name}@workspace:packages/a\"|" yarn.lock
  if [[ "$(grep -c "\"${name}@workspace:packages/a\"" yarn.lock)" -ne 2 ]]; then
    echo "::error::Failed to rename the workspace in yarn.lock."
    exit 1
  fi
fi

git init -q
git config user.name github-actions
git config user.email github-actions@github.com
# Leave out the caller's checkout of this repository.
for entry in *; do
  if [[ -d "$entry/.git" ]]; then
    echo "/$entry/" >>.git/info/exclude
  fi
done
git add -A
git commit -q -m "Test fixture"
