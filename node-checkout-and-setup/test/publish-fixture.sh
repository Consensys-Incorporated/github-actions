#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Publishes node-checkout-and-setup/test-fixture, as committed at HEAD, as the
# root of the test-fixtures/node-checkout-and-setup branch. Some tests need a
# ref of this repository whose root is a Yarn workspace. They use the branch as
# it is, so it doesn't have to match the fixture: run this from main only when
# those tests should use a newer fixture. Every pull request uses the branch
# from then on, so don't run it from a pull request's branch.

set -euo pipefail

branch="test-fixtures/node-checkout-and-setup"
tree="$(git rev-parse HEAD:node-checkout-and-setup/test-fixture)"
commit="$(git commit-tree "$tree" -m "Test fixture for node-checkout-and-setup")"
git push --force origin "$commit:refs/heads/$branch"
echo "Published $commit as $branch."
