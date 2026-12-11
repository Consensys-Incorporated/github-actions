#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Runs the bundled check script, dist/check-changelog.js, against fixture git
# repositories and asserts that each passes or fails. Needs only Node.js. Set
# SCRIPT to the absolute path of another script to run that instead, such as
# scripts/check-changelog.ts (which needs npm ci in check-changelog/).
#
# Usage: [SCRIPT=<path>] test/fixtures.sh

set -euo pipefail

ACTION_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${SCRIPT:-$ACTION_DIR/dist/check-changelog.js}"
PR=42
WORK="$(mktemp -d "${TMPDIR:-/tmp}/check-changelog-test.XXXXXX")"
FAILURES="$WORK/failures"
: >"$FAILURES"

export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

BASE_BRANCH=main

# Every fixture's root package.json names its package manager, which the check
# requires.
YARN="yarn@4.19.0"

# Content of files outside the fixture repositories, which the output must
# never show. Short enough to fit in the snippet of a JSON parse error.
SECRET="LEAK-6f1d"

# changelog <unreleased entries> [<version> <entries>]...
changelog() {
  local unreleased="$1"
  shift
  printf '# Changelog\n\nAll notable changes to this project will be documented in this file.\n\n'
  printf 'The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),\n'
  printf 'and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).\n\n'
  printf '## [Unreleased]\n\n'
  if [[ -n "$unreleased" ]]; then
    printf '### Added\n\n%s\n\n' "$unreleased"
  fi
  while (($# >= 2)); do
    printf '## [%s]\n\n### Changed\n\n%s\n\n' "$1" "$2"
    shift 2
  done
  printf '## [1.0.0]\n\n### Added\n\n- Initial release ([#1](https://github.com/o/r/pull/1))\n\n'
  printf '[Unreleased]: https://github.com/o/r/compare/v1.0.0...HEAD\n'
  printf '[1.0.0]: https://github.com/o/r/releases/tag/v1.0.0\n'
}

# package_json <name> <version> <private> [<dependency range>] [<devDependency range>]
package_json() {
  local name="$1" version="$2" private="$3" dep="${4:-^1.0.0}" dev_dep="${5:-^1.0.0}"
  jq -n --arg name "$name" --arg version "$version" --argjson private "$private" \
    --arg dep "$dep" --arg devDep "$dev_dep" '
    {name: $name, version: $version}
    + (if $private then {private: true} else {} end)
    + {
        scripts: {build: "tsc"},
        dependencies: {"some-dep": $dep},
        devDependencies: {"some-dev-dep": $devDep}
      }'
}

# Pushes HEAD to the fixture's bare origin as the base branch.
publish_base() {
  git push -q origin "HEAD:refs/heads/$BASE_BRANCH"
}

new_repo() {
  local dir="$1"
  git init -q --bare "$dir.origin.git"
  git init -q "$dir"
  cd "$dir"
  git checkout -q -b "$BASE_BRANCH"
  git remote add origin "$dir.origin.git"
}

# Creates <dir>: a monorepo committed on the base branch, pushed to a bare
# origin, with a feature branch checked out.
monorepo() {
  new_repo "$1"
  jq -n --arg pm "$YARN" \
    '{name: "root", version: "1.0.0", private: true, packageManager: $pm, workspaces: ["packages/*"]}' \
    >package.json
  for pkg in pub other; do
    mkdir -p "packages/$pkg/src"
    package_json "$pkg" 1.0.0 false >"packages/$pkg/package.json"
    changelog "" >"packages/$pkg/CHANGELOG.md"
    echo "export const x = 1;" >"packages/$pkg/src/index.ts"
  done
  mkdir -p packages/priv/src .github/workflows
  package_json priv 1.0.0 true >packages/priv/package.json
  echo "export const x = 1;" >packages/priv/src/index.ts
  echo "name: ci" >.github/workflows/ci.yml
  git add -A
  git commit -q -m base
  publish_base
  git checkout -q -b feature
}

# Creates <dir>: a single-package repository (no workspaces).
single_repo() {
  new_repo "$1"
  package_json single 1.0.0 false | jq --arg pm "$YARN" '.packageManager = $pm' >package.json
  changelog "" >CHANGELOG.md
  git add -A
  git commit -q -m base
  publish_base
  git checkout -q -b feature
}

commit() {
  git add -A
  git commit -q -m change
}

# Prints each output line the runner would take as a workflow command, other
# than the script's own: everything outside a ::stop-commands:: region except
# its markers and the fetch-failure warning. Also complains if the output does
# not start by stopping commands or does not end with them resumed. The runner
# splits lines on \r as well as \n and ignores leading whitespace.
stray_commands() {
  local line token="" first=true
  tr '\r' '\n' | {
    while IFS= read -r line; do
      line="${line#"${line%%[![:space:]]*}"}"
      if [[ "$first" == true && "$line" != ::stop-commands::* ]]; then
        echo "(output does not start with ::stop-commands::)"
      fi
      first=false
      if [[ -n "$token" ]]; then
        if [[ "$line" == "::$token::" ]]; then
          token=""
        fi
      elif [[ "$line" == ::stop-commands::* ]]; then
        token="${line#::stop-commands::}"
      elif [[ "$line" == ::* && "$line" != "::warning::Could not fetch "* ]]; then
        echo "$line"
      fi
    done
    if [[ -n "$token" ]]; then
      echo "(commands not resumed)"
    fi
  }
}

# expect <pass|fail> <name> [<string the output must contain>...]
#
# Also fails if stray_commands finds anything, or if the output shows $SECRET.
expect() {
  local expected="$1" name="$2"
  shift 2
  local output status actual=pass ok=true
  set +e
  output="$(node "$SCRIPT" . "$BASE_BRANCH" "$PR" 2>&1)"
  status=$?
  set -e
  if ((status != 0)); then
    actual=fail
  fi
  [[ "$actual" == "$expected" ]] || ok=false
  for pattern in "$@"; do
    grep -qF -- "$pattern" <<<"$output" || ok=false
  done
  if grep -qF -- "$SECRET" <<<"$output"; then
    echo "    output shows $SECRET"
    ok=false
  fi
  local stray
  stray="$(stray_commands <<<"$output")"
  if [[ -n "$stray" ]]; then
    echo "    stray workflow commands: $stray"
    ok=false
  fi
  if [[ "$ok" == true ]]; then
    echo "ok - $name ($actual)"
  else
    echo "not ok - $name: expected $expected, got $actual; required output: $*"
    while IFS= read -r line; do echo "    $line"; done <<<"$output"
    echo "$name" >>"$FAILURES"
  fi
}

entry="- Add a thing ([#$PR](https://github.com/o/r/pull/$PR))"
other_entry="- Add another thing ([#7](https://github.com/o/r/pull/7))"

case_code_with_entry() {
  monorepo "$WORK/code-with-entry"
  echo "export const y = 2;" >>packages/pub/src/index.ts
  changelog "$entry" >packages/pub/CHANGELOG.md
  commit
  expect pass "code change with Unreleased entry"
}

case_code_without_entry() {
  monorepo "$WORK/code-without-entry"
  echo "export const y = 2;" >>packages/pub/src/index.ts
  changelog "$other_entry" >packages/pub/CHANGELOG.md
  commit
  expect fail "code change without entry" \
    "Changelog check failed for package packages/pub" "packages/pub/CHANGELOG.md" '"Unreleased" section' "no-changelog"
}

# git quotes non-ASCII paths unless core.quotePath is off.
case_non_ascii_path_without_entry() {
  monorepo "$WORK/non-ascii-path"
  echo "export const z = 3;" >"packages/pub/src/naïve.ts"
  commit
  expect fail "non-ASCII path without entry" "Changelog check failed for package packages/pub"
}

case_private_only() {
  monorepo "$WORK/private-only"
  echo "export const y = 2;" >>packages/priv/src/index.ts
  commit
  expect pass "change only in a private package"
}

case_tests_and_docs_only() {
  monorepo "$WORK/tests-only"
  echo "test" >packages/pub/src/index.test.ts
  echo "test" >packages/pub/src/index.spec.ts
  mkdir -p packages/pub/src/__tests__ packages/pub/docs
  echo "test" >packages/pub/src/__tests__/a.ts
  echo "docs" >packages/pub/docs/a.md
  commit
  expect pass "change only in tests and docs"
}

case_changelog_only() {
  monorepo "$WORK/changelog-only"
  changelog "$other_entry" >packages/pub/CHANGELOG.md
  commit
  expect pass "change only in CHANGELOG.md"
}

case_deleted_package() {
  monorepo "$WORK/deleted-package"
  git rm -rq packages/other
  commit
  expect pass "public package deleted" "Skipping packages/other: its package.json was deleted"
}

# With packages/group/*, a file maps to packages/group/foo, not to
# packages/group, which has no package.json.
case_nested_workspace_pattern() {
  new_repo "$WORK/nested-workspace-pattern"
  jq -n --arg pm "$YARN" \
    '{name: "root", version: "1.0.0", private: true, packageManager: $pm, workspaces: ["packages/group/*"]}' \
    >package.json
  mkdir -p packages/group/foo/src
  package_json foo 1.0.0 false >packages/group/foo/package.json
  changelog "" >packages/group/foo/CHANGELOG.md
  echo "export const x = 1;" >packages/group/foo/src/index.ts
  commit
  publish_base
  git checkout -q -b feature
  echo "export const y = 2;" >>packages/group/foo/src/index.ts
  changelog "$entry" >packages/group/foo/CHANGELOG.md
  commit
  expect pass "packages/group/* workspace pattern" \
    "CHANGELOG.md for packages/group/foo has been correctly updated."
}

# A ! pattern excludes packages wherever it is in the list.
# yarn_exclusion <dir> <workspaces JSON>
yarn_exclusion() {
  monorepo "$1"
  jq --argjson ws "$2" '.workspaces = $ws' package.json >package.json.tmp
  mv package.json.tmp package.json
  commit
  publish_base
  echo "export const y = 2;" >>packages/other/src/index.ts
  commit
}

case_yarn_exclusion_after() {
  yarn_exclusion "$WORK/yarn-exclusion-after" '["packages/*", "!packages/other"]'
  expect pass "Yarn: change in a package excluded by a later ! pattern" "No package code changes detected"
}

case_yarn_exclusion_before() {
  yarn_exclusion "$WORK/yarn-exclusion-before" '["!packages/other", "packages/*"]'
  expect pass "Yarn: change in a package excluded by an earlier ! pattern" "No package code changes detected"
}

case_yarn_exclusion_other_package() {
  yarn_exclusion "$WORK/yarn-exclusion-other-package" '["packages/*", "!packages/other"]'
  echo "export const y = 2;" >>packages/pub/src/index.ts
  commit
  expect fail "Yarn: ! pattern excludes only the packages it matches" \
    "Changelog check failed for package packages/pub"
}

# A lockfile inside a package, as with pnpm's shared-workspace-lockfile=false.
case_package_lockfiles_only() {
  monorepo "$WORK/package-lockfiles-only"
  for lockfile in pnpm-lock.yaml yarn.lock package-lock.json npm-shrinkwrap.json bun.lock; do
    echo "# lockfile" >"packages/pub/$lockfile"
  done
  commit
  expect pass "change only in lockfiles inside a package" "No package code changes detected"
}

# Patterns that match no package are a mistake, not a single package.
case_patterns_match_no_package() {
  monorepo "$WORK/patterns-match-no-package"
  jq '.workspaces = ["apps/*"]' package.json >package.json.tmp
  mv package.json.tmp package.json
  changelog "$entry" >CHANGELOG.md
  commit
  expect fail "workspace patterns that match no package" "The workspace patterns match no package."
}

case_yarn_workspaces_object_form() {
  monorepo "$WORK/yarn-workspaces-object-form"
  jq '.workspaces = {packages: .workspaces}' package.json >package.json.tmp
  mv package.json.tmp package.json
  echo "export const y = 2;" >>packages/pub/src/index.ts
  changelog "$entry" >packages/pub/CHANGELOG.md
  commit
  expect fail "Yarn: workspaces object form" \
    'The object form, {"packages": [...]}, is not supported'
}

case_unsupported_package_manager() {
  monorepo "$WORK/unsupported-package-manager"
  jq '.packageManager = "bun@1.3.0"' package.json >package.json.tmp
  mv package.json.tmp package.json
  commit
  expect fail "unsupported packageManager" "Unsupported packageManager 'bun' in package.json"
}

# The packageManager field is required, with an exact version. A change that
# would pass with a valid field fails without one.
# set_package_manager <jq filter>: applies the filter to the root package.json
# and commits it on the feature branch, with a change and its entry.
set_package_manager() {
  jq "$1" package.json >package.json.tmp
  mv package.json.tmp package.json
  echo "export const y = 2;" >>packages/pub/src/index.ts
  changelog "$entry" >packages/pub/CHANGELOG.md
  commit
}

missing_package_manager="The packageManager field in package.json is missing, empty or not a string."

case_package_manager_missing() {
  monorepo "$WORK/package-manager-missing"
  set_package_manager 'del(.packageManager)'
  expect fail "Yarn: packageManager missing" "$missing_package_manager" '"packageManager": "pnpm@<version>"'
}

case_package_manager_bare_name() {
  monorepo "$WORK/package-manager-bare-name"
  set_package_manager '.packageManager = "yarn"'
  expect fail "packageManager without a version" \
    "The packageManager field in package.json must be yarn@<version>" '"packageManager": "yarn@<version>"'
}

case_package_manager_hash() {
  monorepo "$WORK/package-manager-hash"
  set_package_manager '.packageManager = "yarn@4.19.0+sha512.0123abcd"'
  expect pass "packageManager with a hash" "CHANGELOG.md for packages/pub has been correctly updated."
}

# Creates <dir>: a pnpm workspace with the given pnpm-workspace.yaml, committed
# on the base branch, with a feature branch checked out. Its packages, all
# public: packages/pub, packages/group, packages/group/inner (nested in
# packages/group), packages/excluded and tools/cli. The root has a
# CHANGELOG.md, for single-package mode.
# pnpm_monorepo <dir> <pnpm-workspace.yaml contents>
pnpm_monorepo() {
  new_repo "$1"
  jq -n '{name: "root", version: "1.0.0", private: true, packageManager: "pnpm@12.26.0"}' \
    >package.json
  printf '%s\n' "$2" >pnpm-workspace.yaml
  changelog "" >CHANGELOG.md
  for pkg in packages/pub packages/group packages/group/inner packages/excluded tools/cli; do
    mkdir -p "$pkg/src"
    package_json "$(basename "$pkg")" 1.0.0 false >"$pkg/package.json"
    changelog "" >"$pkg/CHANGELOG.md"
    echo "export const x = 1;" >"$pkg/src/index.ts"
  done
  commit
  publish_base
  git checkout -q -b feature
}

# The ! pattern comes first: pnpm applies it wherever it is.
PNPM_WORKSPACE="packages:
  - '!packages/excluded'
  - 'packages/*'
  - 'packages/group/*'
  - tools/cli"

case_pnpm_with_entry() {
  pnpm_monorepo "$WORK/pnpm-with-entry" "$PNPM_WORKSPACE"
  echo "export const y = 2;" >>packages/pub/src/index.ts
  changelog "$entry" >packages/pub/CHANGELOG.md
  commit
  expect pass "pnpm: code change with Unreleased entry" \
    "monorepo mode" "CHANGELOG.md for packages/pub has been correctly updated."
}

case_pnpm_without_entry() {
  pnpm_monorepo "$WORK/pnpm-without-entry" "$PNPM_WORKSPACE"
  echo "export const y = 2;" >>packages/pub/src/index.ts
  # The root changelog doesn't count for a package.
  changelog "$entry" >CHANGELOG.md
  commit
  expect fail "pnpm: code change without entry" "Changelog check failed for package packages/pub"
}

# packages/group/* includes packages/group/inner, and a file there belongs to
# it, not to packages/group.
case_pnpm_nested_package() {
  pnpm_monorepo "$WORK/pnpm-nested-package" "$PNPM_WORKSPACE"
  echo "export const y = 2;" >>packages/group/inner/src/index.ts
  changelog "$entry" >packages/group/inner/CHANGELOG.md
  commit
  expect pass "pnpm: change in a nested package, entry only there" \
    "CHANGELOG.md for packages/group/inner has been correctly updated."
}

case_pnpm_nested_package_without_entry() {
  pnpm_monorepo "$WORK/pnpm-nested-package-without-entry" "$PNPM_WORKSPACE"
  echo "export const y = 2;" >>packages/group/inner/src/index.ts
  changelog "$entry" >packages/group/CHANGELOG.md
  commit
  expect fail "pnpm: change in a nested package, entry only in the enclosing package" \
    "Changelog check failed for package packages/group/inner"
}

case_pnpm_exact_path() {
  pnpm_monorepo "$WORK/pnpm-exact-path" "$PNPM_WORKSPACE"
  echo "export const y = 2;" >>tools/cli/src/index.ts
  commit
  expect fail "pnpm: change in a package listed by exact path, without entry" \
    "Changelog check failed for package tools/cli"
}

case_pnpm_excluded_package() {
  pnpm_monorepo "$WORK/pnpm-excluded-package" "$PNPM_WORKSPACE"
  echo "export const y = 2;" >>packages/excluded/src/index.ts
  commit
  expect pass "pnpm: change in a package excluded by a ! pattern" \
    "No package code changes detected"
}

case_pnpm_package_lockfile_only() {
  pnpm_monorepo "$WORK/pnpm-package-lockfile-only" "$PNPM_WORKSPACE"
  echo "lockfileVersion: '9.0'" >packages/pub/pnpm-lock.yaml
  commit
  expect pass "pnpm: change only in a package's pnpm-lock.yaml" "No package code changes detected"
}

# Without a non-empty packages list, the root is the only package.
# pnpm_single <dir> <pnpm-workspace.yaml contents>
pnpm_single() {
  pnpm_monorepo "$1" "$2"
  echo "export const y = 2;" >>packages/pub/src/index.ts
  changelog "$entry" >CHANGELOG.md
  commit
}

case_pnpm_settings_only() {
  pnpm_single "$WORK/pnpm-settings-only" "catalog:
  some-dep: ^1.0.0
onlyBuiltDependencies:
  - esbuild"
  expect pass "pnpm: pnpm-workspace.yaml without packages" "single-repo mode"
}

case_pnpm_empty_packages() {
  pnpm_single "$WORK/pnpm-empty-packages" "packages: []"
  expect pass "pnpm: pnpm-workspace.yaml with packages: []" "single-repo mode"
}

case_pnpm_no_workspace_file() {
  pnpm_single "$WORK/pnpm-no-workspace-file" ""
  git rm -q pnpm-workspace.yaml
  commit
  expect pass "pnpm: no pnpm-workspace.yaml" "single-repo mode"
}

case_pnpm_root_only_packages() {
  pnpm_monorepo "$WORK/pnpm-root-only-packages" "packages: ['.']"
  echo "x" >index.js
  commit
  expect fail "pnpm: packages lists only the root, without entry" \
    "name only the root" "single-repo mode" '"Unreleased" section'
}

# Deleting a nested package's package.json folds its files into the enclosing
# package, so a file still there counts as a change to that package.
case_pnpm_nested_package_folded() {
  pnpm_monorepo "$WORK/pnpm-nested-package-folded" "$PNPM_WORKSPACE"
  git rm -q packages/group/inner/package.json packages/group/inner/CHANGELOG.md
  echo "export const y = 2;" >>packages/group/inner/src/index.ts
  commit
  expect fail "pnpm: nested package folded into the enclosing one, without entry" \
    "Skipping packages/group/inner: its package.json was deleted" \
    "Changelog check failed for package packages/group"
}

case_pnpm_single_without_entry() {
  pnpm_monorepo "$WORK/pnpm-single-without-entry" "catalog: {}"
  echo "x" >index.js
  commit
  expect fail "pnpm: single package without entry" "single-repo mode" '"Unreleased" section'
}

# Like pnpm, the check ignores the workspaces field: with it, packages/pub
# would not be a package, and the root CHANGELOG.md has no entry.
case_pnpm_with_workspaces_field() {
  pnpm_monorepo "$WORK/pnpm-with-workspaces-field" "$PNPM_WORKSPACE"
  jq '.workspaces = ["tools/*"]' package.json >package.json.tmp
  mv package.json.tmp package.json
  echo "export const y = 2;" >>packages/pub/src/index.ts
  changelog "$entry" >packages/pub/CHANGELOG.md
  commit
  expect pass "pnpm: the workspaces field is ignored" \
    "monorepo mode" "CHANGELOG.md for packages/pub has been correctly updated."
}

# The object form, which fails under Yarn, is ignored too.
case_pnpm_with_workspaces_object() {
  pnpm_monorepo "$WORK/pnpm-with-workspaces-object" "$PNPM_WORKSPACE"
  jq '.workspaces = {packages: ["tools/*"]}' package.json >package.json.tmp
  mv package.json.tmp package.json
  echo "export const y = 2;" >>packages/pub/src/index.ts
  changelog "$entry" >packages/pub/CHANGELOG.md
  commit
  expect pass "pnpm: the workspaces object form is ignored" \
    "monorepo mode" "CHANGELOG.md for packages/pub has been correctly updated."
}

case_pnpm_unsupported_pattern() {
  pnpm_monorepo "$WORK/pnpm-unsupported-pattern" "packages:
  - 'packages/**'"
  echo "export const y = 2;" >>packages/pub/src/index.ts
  changelog "$entry" >packages/pub/CHANGELOG.md
  commit
  expect fail "pnpm: unsupported workspace pattern" \
    'Unsupported workspace pattern "packages/**".'
}

case_pnpm_packages_not_a_list() {
  pnpm_monorepo "$WORK/pnpm-packages-not-a-list" "packages: packages/*"
  echo "export const y = 2;" >>packages/pub/src/index.ts
  commit
  expect fail "pnpm: packages is not a list" \
    "The packages key in pnpm-workspace.yaml must be a list of strings."
}

case_workflows_only() {
  monorepo "$WORK/workflows-only"
  echo "name: ci2" >.github/workflows/ci.yml
  commit
  expect pass "change only in .github/workflows/"
}

case_version_only() {
  monorepo "$WORK/version-only"
  package_json pub 1.1.0 false >packages/pub/package.json
  commit
  expect pass "package.json version bump only" "only contains version changes"
}

# Only the package's own package.json gets the package.json analysis: a
# version-only change to any other JSON file is a code change.
# other_json_version_only <dir> <file>
other_json_version_only() {
  monorepo "$1"
  mkdir -p "$(dirname "$2")"
  jq -n '{version: "1.0.0"}' >"$2"
  commit
  publish_base
  jq -n '{version: "1.1.0"}' >"$2"
  commit
  expect fail "version change in $2" "Changelog check failed for package packages/pub"
}

case_suffix_package_json_version_only() {
  other_json_version_only "$WORK/suffix-package-json" packages/pub/schema-package.json
}

case_nested_package_json_version_only() {
  other_json_version_only "$WORK/nested-package-json" packages/pub/src/fixture/package.json
}

case_dev_deps_only() {
  monorepo "$WORK/dev-deps-only"
  package_json pub 1.0.0 false ^1.0.0 ^2.0.0 >packages/pub/package.json
  commit
  expect pass "package.json devDependencies only" "only contains dev dependency changes"
}

case_version_and_dev_deps() {
  monorepo "$WORK/version-and-dev-deps"
  package_json pub 1.1.0 false ^1.0.0 ^2.0.0 >packages/pub/package.json
  commit
  expect pass "package.json version bump and devDependencies" \
    "only contains version and dev dependency changes"
}

case_downgrade() {
  monorepo "$WORK/downgrade"
  package_json pub 1.1.0 false >packages/pub/package.json
  commit
  publish_base
  package_json pub 1.0.0 false ^2.0.0 >packages/pub/package.json
  commit
  expect pass "package.json version downgrade" "version downgrade (revert)"
}

case_version_and_deps_entry_in_version_section() {
  monorepo "$WORK/version-and-deps-ok"
  package_json pub 1.1.0 false ^2.0.0 >packages/pub/package.json
  # Unreleased does not link the PR; the 1.1.0 section does.
  changelog "" 1.1.0 "$entry" >packages/pub/CHANGELOG.md
  commit
  expect pass "version bump and dependencies change, entry under the new version"
}

case_version_and_deps_entry_in_unreleased_only() {
  monorepo "$WORK/version-and-deps-unreleased"
  package_json pub 1.1.0 false ^2.0.0 >packages/pub/package.json
  changelog "$entry" >packages/pub/CHANGELOG.md
  commit
  expect fail "version bump and dependencies change, entry under Unreleased only" \
    "Could not find section for version '1.1.0'"
}

case_version_and_deps_version_section_without_entry() {
  monorepo "$WORK/version-and-deps-no-entry"
  package_json pub 1.1.0 false ^2.0.0 >packages/pub/package.json
  changelog "$entry" 1.1.0 "$other_entry" >packages/pub/CHANGELOG.md
  commit
  expect fail "version bump and dependencies change, new version section without entry" \
    '"1.1.0" section'
}

case_invalid_version_and_deps() {
  monorepo "$WORK/invalid-version-and-deps"
  package_json pub 1.1 false ^2.0.0 >packages/pub/package.json
  changelog "$entry" >packages/pub/CHANGELOG.md
  commit
  expect fail "version bump to invalid semver and dependencies change" \
    "The new version '1.1' in packages/pub/package.json is not valid semver" "no-changelog"
}

case_two_packages_one_missing() {
  monorepo "$WORK/two-packages-one-missing"
  echo "export const y = 2;" >>packages/pub/src/index.ts
  echo "export const y = 2;" >>packages/other/src/index.ts
  changelog "$entry" >packages/pub/CHANGELOG.md
  commit
  expect fail "two packages, one missing its entry" \
    "CHANGELOG.md for packages/pub has been correctly updated." \
    "Changelog check failed for package packages/other" \
    "One or more changelog checks failed"
}

case_two_packages_both_missing() {
  monorepo "$WORK/two-packages-both-missing"
  echo "export const y = 2;" >>packages/pub/src/index.ts
  echo "export const y = 2;" >>packages/other/src/index.ts
  commit
  expect fail "two packages, both missing entries" \
    "Changelog check failed for package packages/pub" \
    "Changelog check failed for package packages/other"
}

# Adds a second workspace root, libs/*, with a package also named pub, and
# publishes it as the new base. libs/ sorts before packages/, so its files are
# seen first.
add_libs_root() {
  jq '.workspaces += ["libs/*"]' package.json >package.json.tmp
  mv package.json.tmp package.json
  mkdir -p libs/pub/src
  package_json libs-pub 1.0.0 "$1" >libs/pub/package.json
  changelog "" >libs/pub/CHANGELOG.md
  echo "export const x = 1;" >libs/pub/src/index.ts
  commit
  publish_base
}

case_same_directory_name_in_two_roots() {
  monorepo "$WORK/same-dir-name"
  add_libs_root false
  echo "export const y = 2;" >>libs/pub/src/index.ts
  echo "export const y = 2;" >>packages/pub/src/index.ts
  changelog "$entry" >packages/pub/CHANGELOG.md
  commit
  expect fail "same directory name in two workspace roots, one missing its entry" \
    "Changelog check failed for package libs/pub" \
    "CHANGELOG.md for packages/pub has been correctly updated."
}

case_same_directory_name_private_in_other_root() {
  monorepo "$WORK/same-dir-name-private"
  add_libs_root true
  echo "export const y = 2;" >>libs/pub/src/index.ts
  echo "export const y = 2;" >>packages/pub/src/index.ts
  commit
  expect fail "public package named like a private one in another root" \
    "Changelog check failed for package packages/pub"
}

case_stale_base() {
  monorepo "$WORK/stale-base"
  echo "export const y = 2;" >>packages/pub/src/index.ts
  changelog "$entry" >packages/pub/CHANGELOG.md
  commit
  # The base branch moves on with a change to another package; the merge-base
  # comparison must not attribute it to this branch.
  git checkout -q "$BASE_BRANCH"
  echo "export const z = 3;" >>packages/other/src/index.ts
  commit
  publish_base
  git checkout -q feature
  expect pass "base branch moved on after branching"
}

# Text from the pull request can contain \r, which starts a new line for the
# runner. Here a changelog line, a version and a file path carry
# \r::warning::injected; the output must show the text, but only where the
# runner does not process commands.
injected=$'\r::warning::injected'

case_injected_changelog_line() {
  monorepo "$WORK/injected-changelog-line"
  echo "export const y = 2;" >>packages/pub/src/index.ts
  changelog "$entry" | sed "s/^### Added\$/### Added$injected/" >packages/pub/CHANGELOG.md
  commit
  expect fail "changelog line with \\r::warning::" "Malformed category header" "::warning::injected"
}

case_injected_version() {
  monorepo "$WORK/injected-version"
  local json
  json="$(package_json pub 1.1.0 false ^2.0.0)"
  printf '%s\n' "${json/1.1.0/1.1$injected}" >packages/pub/package.json
  changelog "$entry" >packages/pub/CHANGELOG.md
  commit
  expect fail "version with \\r::warning::" "is not valid semver" "::warning::injected"
}

case_injected_file_path() {
  monorepo "$WORK/injected-file-path"
  echo "export const y = 2;" >"packages/pub/src/a${injected}.ts"
  echo "export const y = 2;" >>packages/pub/src/index.ts
  commit
  expect fail "file path with \\r::warning::" "Changelog check failed for package packages/pub"
}

# git C-quotes a path with control characters unless the list is
# NUL-separated, and a quoted path maps to no package.
case_control_character_path_without_entry() {
  monorepo "$WORK/control-character-path"
  echo "export const y = 2;" >"packages/pub/src/a"$'\r'"b.ts"
  commit
  expect fail "path with \\r, without entry" "Changelog check failed for package packages/pub"
}

# git lists a moved file only at its new path unless renames are off, so the
# package it moved out of would not count as changed.
case_file_moved_to_another_package() {
  monorepo "$WORK/file-moved-to-another-package"
  git mv packages/pub/src/index.ts packages/other/src/moved.ts
  changelog "$entry" >packages/other/CHANGELOG.md
  commit
  expect fail "file moved to another package, entry only there" \
    "Changelog check failed for package packages/pub"
}

case_file_moved_out_of_workspaces() {
  monorepo "$WORK/file-moved-out-of-workspaces"
  git mv packages/pub/src/index.ts moved.ts
  commit
  expect fail "file moved out of the workspaces" "Changelog check failed for package packages/pub"
}

# The script's own warning is emitted with commands resumed, and git's
# multi-line error in it is escaped onto one line.
case_fetch_fails() {
  monorepo "$WORK/fetch-fails"
  echo "export const y = 2;" >>packages/pub/src/index.ts
  changelog "$entry" >packages/pub/CHANGELOG.md
  commit
  git remote set-url origin "$WORK/does-not-exist.git"
  expect pass "base branch fetch fails" "::warning::Could not fetch main; using origin/main" "%0A"
}

# The pull request controls the checkout, so a file the script reads can be a
# symbolic link to any file on the runner. The script must refuse it rather
# than show the target's contents in an error.
# secret_file <name> <contents>: creates $WORK/<name> and prints its path.
secret_file() {
  printf '%s\n' "$2" >"$WORK/$1"
  echo "$WORK/$1"
}

case_symlinked_root_package_json() {
  single_repo "$WORK/symlinked-root-package-json"
  ln -sf "$(secret_file root-package.json "$SECRET is not JSON")" package.json
  changelog "$entry" >CHANGELOG.md
  commit
  expect fail "root package.json is a symbolic link" "package.json is a symbolic link"
}

case_symlinked_pnpm_workspace() {
  pnpm_monorepo "$WORK/symlinked-pnpm-workspace" "$PNPM_WORKSPACE"
  ln -sf "$(secret_file pnpm-workspace.yaml "packages: [$SECRET")" pnpm-workspace.yaml
  commit
  expect fail "pnpm-workspace.yaml is a symbolic link" "pnpm-workspace.yaml is a symbolic link"
}

case_symlinked_package_json() {
  monorepo "$WORK/symlinked-package-json"
  ln -sf "$(secret_file package.json "$SECRET is not JSON")" packages/pub/package.json
  echo "export const y = 2;" >>packages/pub/src/index.ts
  commit
  expect fail "package package.json is a symbolic link" \
    "packages/pub/package.json is a symbolic link" "Changelog check failed for package packages/pub"
}

case_symlinked_changelog() {
  monorepo "$WORK/symlinked-changelog"
  ln -sf "$(secret_file CHANGELOG.md "$(changelog "$entry" | sed "s/^### Added\$/### $SECRET/")")" \
    packages/pub/CHANGELOG.md
  echo "export const y = 2;" >>packages/pub/src/index.ts
  commit
  expect fail "package CHANGELOG.md is a symbolic link" \
    "packages/pub/CHANGELOG.md is a symbolic link"
}

# A link to a file inside the repository is refused too.
case_symlinked_changelog_in_repo() {
  monorepo "$WORK/symlinked-changelog-in-repo"
  changelog "$entry" >packages/other/CHANGELOG.md
  ln -sf ../other/CHANGELOG.md packages/pub/CHANGELOG.md
  echo "export const y = 2;" >>packages/pub/src/index.ts
  commit
  expect fail "package CHANGELOG.md links to another in the repository" \
    "packages/pub/CHANGELOG.md is a symbolic link"
}

case_single_repo_with_entry() {
  single_repo "$WORK/single-with-entry"
  echo "x" >index.js
  changelog "$entry" >CHANGELOG.md
  commit
  expect pass "single repo with Unreleased entry" "single-repo mode"
}

case_single_repo_without_entry() {
  single_repo "$WORK/single-without-entry"
  echo "x" >index.js
  commit
  expect fail "single repo without entry" '"Unreleased" section'
}

# Not `if ! (...)`: bash ignores set -e inside a condition, so a failed
# setup step would go unnoticed.
for case_fn in $(declare -F | awk '{print $3}' | grep '^case_'); do
  set +e
  (
    set -e
    cd "$WORK"
    "$case_fn"
  )
  status=$?
  set -e
  if ((status != 0)); then
    echo "not ok - $case_fn: fixture setup failed"
    echo "$case_fn" >>"$FAILURES"
  fi
done

count="$(wc -l <"$FAILURES" | tr -d ' ')"
if ((count > 0)); then
  echo "$count failure(s):"
  cat "$FAILURES"
  exit 1
fi
echo "All fixture tests passed."
