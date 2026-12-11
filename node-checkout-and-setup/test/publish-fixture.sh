#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Publishes the test fixtures, as committed at HEAD, each as the root of its
# own branch:
#
#   node-checkout-and-setup/test-fixture       test-fixtures/node-checkout-and-setup
#   node-checkout-and-setup/test-fixture-pnpm  test-fixtures/node-checkout-and-setup-pnpm
#
# Some tests need a ref of this repository whose root is a Yarn or pnpm
# workspace. The test workflow runs this on main. All pull requests share the
# branches, so it publishes only when HEAD is main's latest commit, and leaves
# a branch alone if it already has its fixture.

set -euo pipefail

head="$(git rev-parse HEAD)"
main="$(git ls-remote origin refs/heads/main | cut -f1)"
if [[ "$head" != "$main" ]]; then
  echo "HEAD ($head) is not main's latest commit ($main). Not publishing."
  exit 0
fi

publish() {
  local fixture="$1" branch="$2" tree published commit
  tree="$(git rev-parse "HEAD:$fixture")"

  published="$(git ls-remote origin "refs/heads/$branch" | cut -f1)"
  if [[ -n "$published" ]]; then
    git fetch -q --depth 1 origin "$published"
    if [[ "$(git rev-parse "$published^{tree}")" == "$tree" ]]; then
      echo "$branch already has the fixture at HEAD."
      return 0
    fi
  fi

  commit="$(git commit-tree "$tree" -m "Test fixture for node-checkout-and-setup ($fixture)")"
  git push --force origin "$commit:refs/heads/$branch"
  echo "Published $commit as $branch."
}

publish node-checkout-and-setup/test-fixture test-fixtures/node-checkout-and-setup
publish node-checkout-and-setup/test-fixture-pnpm test-fixtures/node-checkout-and-setup-pnpm
