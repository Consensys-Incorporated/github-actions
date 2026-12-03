#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Publishes node-checkout-and-setup/test-fixture, as committed at HEAD, as the
# root of the test-fixtures/node-checkout-and-setup branch. Some tests need a
# ref of this repository whose root is a Yarn workspace. The test workflow runs
# this on every push to main that changes the action; it does nothing if the
# branch already has the fixture. Every pull request uses the branch, so don't
# run it from a pull request's branch.

set -euo pipefail

branch="test-fixtures/node-checkout-and-setup"
tree="$(git rev-parse HEAD:node-checkout-and-setup/test-fixture)"

if git fetch -q --depth 1 origin "refs/heads/$branch" &&
  [[ "$(git rev-parse 'FETCH_HEAD^{tree}')" == "$tree" ]]; then
  echo "$branch already has the fixture at HEAD."
  exit 0
fi

commit="$(git commit-tree "$tree" -m "Test fixture for node-checkout-and-setup")"
git push --force origin "$commit:refs/heads/$branch"
echo "Published $commit as $branch."
