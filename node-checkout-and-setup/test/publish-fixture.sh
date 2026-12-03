#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Publishes node-checkout-and-setup/test-fixture, as committed at HEAD, as the
# root of the test-fixtures/node-checkout-and-setup branch. Some tests need a
# ref of this repository whose root is a Yarn workspace. The test workflow runs
# this on main. All pull requests share the branch, so it publishes only when
# HEAD is main's latest commit, and does nothing if the branch already has the
# fixture.

set -euo pipefail

branch="test-fixtures/node-checkout-and-setup"
head="$(git rev-parse HEAD)"
tree="$(git rev-parse HEAD:node-checkout-and-setup/test-fixture)"

main="$(git ls-remote origin refs/heads/main | cut -f1)"
if [[ "$head" != "$main" ]]; then
  echo "HEAD ($head) is not main's latest commit ($main). Not publishing."
  exit 0
fi

published="$(git ls-remote origin "refs/heads/$branch" | cut -f1)"
if [[ -n "$published" ]]; then
  git fetch -q --depth 1 origin "$published"
  if [[ "$(git rev-parse "$published^{tree}")" == "$tree" ]]; then
    echo "$branch already has the fixture at HEAD."
    exit 0
  fi
fi

commit="$(git commit-tree "$tree" -m "Test fixture for node-checkout-and-setup")"
git push --force origin "$commit:refs/heads/$branch"
echo "Published $commit as $branch."
