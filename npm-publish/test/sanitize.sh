#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Tests scripts/sanitize.sh for pnpm projects (the Yarn path is tested with
# real Yarn in the test workflow): which checks reject a project, and what it
# removes or rewrites. Projects with a pnpm-workspace.yaml need mikefarah yq
# v4, as the action does.
#
# Usage: test/sanitize.sh

set -euo pipefail

ACTION_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SANITIZE="$ACTION_DIR/scripts/sanitize.sh"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/npm-publish-sanitize-test.XXXXXX")"
trap 'rm -rf -- "$WORK"' EXIT
failures=0

check() {
  local name="$1"
  shift
  if "$@"; then
    echo "ok - $name"
  else
    echo "not ok - $name"
    while IFS= read -r line; do echo "    $line"; done <<<"$LOG"
    failures=$((failures + 1))
  fi
}

# project <name> [<pnpm-workspace.yaml>]: creates a pnpm project in
# $WORK/<name>, with a public root and, if given, the pnpm-workspace.yaml
# content, and sets PROJECT to its path.
project() {
  PROJECT="$WORK/$1"
  mkdir -p "$PROJECT"
  echo '{"name": "@test/root", "version": "1.0.0", "packageManager": "pnpm@12.26.0"}' >"$PROJECT/package.json"
  if (($# > 1)); then
    printf '%s\n' "$2" >"$PROJECT/pnpm-workspace.yaml"
  fi
}

# package <path> <package.json>: adds a package to $PROJECT.
package() {
  mkdir -p "$PROJECT/$1"
  echo "$2" >"$PROJECT/$1/package.json"
}

# run_sanitize [VAR=value...]: runs sanitize.sh in $PROJECT.
run_sanitize() {
  : >"$WORK/output"
  set +e
  LOG="$(cd "$PROJECT" && env GITHUB_OUTPUT="$WORK/output" "$@" "$SANITIZE" 2>&1)"
  STATUS=$?
  set -e
}

# rejected <message>: sanitize.sh failed with <message> and wrote no output.
rejected() {
  ((STATUS != 0)) && grep -qF -- "$1" <<<"$LOG" && [[ ! -s "$WORK/output" ]]
}

succeeded() {
  ((STATUS == 0)) && grep -qx 'package-manager=pnpm' "$WORK/output" && ! grep -q yarn-rc-filename "$WORK/output"
}

all_scripts='{"prepublish": "x", "prepublishOnly": "x", "prepack": "x", "postpack": "x", "prepare": "x", "publish": "x", "postpublish": "x", "build": "x", "test": "x"}'

# A single package, without pnpm-workspace.yaml (so without yq).
project single
jq --argjson scripts "$all_scripts" '. + {scripts: $scripts}' "$PROJECT/package.json" >"$WORK/manifest"
mv "$WORK/manifest" "$PROJECT/package.json"
printf 'registry=https://mirror.example.com/\n@other:registry=https://npm.example.com/\n' >"$PROJECT/.npmrc"
run_sanitize
single_sanitized() {
  succeeded && [[ "$(jq -c '.scripts' "$PROJECT/package.json")" == '{"build":"x","test":"x"}' ]] &&
    test ! -e "$PROJECT/.npmrc" && test ! -e "$PROJECT/pnpm-workspace.yaml"
}
check "single package: lifecycle scripts pnpm runs when packing or publishing are removed, other scripts kept; .npmrc with a mirror and another scope's registry deleted" single_sanitized

# .npmrc settings for the published package's scope.
# shellcheck disable=SC2016 # A literal ${REGISTRY}, which npm would expand.
for line in '@test:registry=https://npm.example.com/' ' @test:registry = "https://npm.example.com/"' \
  "@TEST:registry='https://npm.example.com/'" '@test:registry=${REGISTRY}' '@test:registry=https://registry.npmjs.org.example.com/'; do
  project npmrc
  printf '; comment\n%s\r\n' "$line" >"$PROJECT/.npmrc"
  run_sanitize
  check ".npmrc line '$line' for the published scope is rejected" rejected "::error::\".npmrc\" sets the registry of @test, a published package's scope,"
  check ".npmrc line '$line': the file is left in place" test -f "$PROJECT/.npmrc"
done
for line in '@test:registry=https://registry.npmjs.org' '@test:registry=https://registry.npmjs.org/' \
  '# @test:registry=https://npm.example.com/' '; @test:registry=https://npm.example.com/' '@tests:registry=https://npm.example.com/'; do
  project npmrc-ok
  printf '%s\n' "$line" >"$PROJECT/.npmrc"
  run_sanitize
  check ".npmrc line '$line' is accepted, and the file deleted" bash -c "(($STATUS == 0)) && test ! -e '$PROJECT/.npmrc'"
done

# publishConfig of a public package.
for publish_config in '{"registry": "https://npm.example.com/"}' '{"@test:registry": "https://npm.example.com/"}' \
  '{"//registry.npmjs.org/:_authToken": "token"}' '{"directory": "dist"}' '{"dry-run": true}' '{"tag": "x"}' \
  '{"otp": "123456"}' '{"provenance": false}' '{"registry": ["https://registry.npmjs.org"]}' \
  '{"access": "private"}' '{"access": ["public"]}'; do
  project publish-config
  jq --argjson config "$publish_config" '. + {publishConfig: $config}' "$PROJECT/package.json" >"$WORK/manifest"
  mv "$WORK/manifest" "$PROJECT/package.json"
  run_sanitize
  check "publishConfig $publish_config is rejected" rejected '::error::"./package.json" sets "publishConfig'
done
for publish_config in '{"registry": "https://registry.npmjs.org"}' '{"@test:registry": "https://registry.npmjs.org/", "access": "public"}' \
  '{"access": "restricted", "main": "dist/index.js", "exports": {".": "./dist/index.js"}, "types": "dist/index.d.ts"}'; do
  project publish-config-ok
  jq --argjson config "$publish_config" '. + {publishConfig: $config}' "$PROJECT/package.json" >"$WORK/manifest"
  mv "$WORK/manifest" "$PROJECT/package.json"
  run_sanitize
  check "publishConfig $publish_config is accepted" succeeded
done

project unsupported
echo '{"name": "x", "version": "1.0.0", "packageManager": "npm@11.0.0"}' >"$PROJECT/package.json"
run_sanitize
check "an unsupported packageManager is rejected" rejected "Unsupported packageManager 'npm'"

project missing-package-manager
echo '{"name": "x", "version": "1.0.0"}' >"$PROJECT/package.json"
run_sanitize
check "a missing packageManager is rejected" rejected \
  "The packageManager field in package.json is missing, empty or not a string."

if ! command -v yq >/dev/null; then
  echo "skip - pnpm workspace tests: yq is not installed"
else
  workspace_yaml='packages:
  - packages/*
  - "!packages/excluded"
catalog:
  is-number: ^7.0.0
catalogs:
  legacy:
    is-number: ^6.0.0
pnpmfile: canary.cjs
ignoreScripts: false
registry: https://example.invalid/
configDependencies:
  left-pad: "1.3.0+sha512-XI5MPzVNApjAyhQzphX8BkmKsKUxD4LdyK24iZeQEWuxs/x6V0XKdA2ycv7rsbfhYm9ICpzTbkS3BOnB6P6Q5g=="'

  # monorepo: a public package, a private one, and an excluded one.
  monorepo() {
    project "$1" "$workspace_yaml"
    package packages/a "$(jq -n --argjson scripts "$all_scripts" '{name: "@test/a", version: "1.0.0", scripts: $scripts}')"
    package packages/private "$(jq -n --argjson scripts "$all_scripts" '{name: "@private/p", version: "1.0.0", private: true, scripts: $scripts, publishConfig: {registry: "https://npm.example.com/", directory: "dist"}}')"
    package packages/excluded '{"name": "@test/excluded", "version": "1.0.0", "scripts": {"prepare": "x"}, "packageManager": "yarn@1.22.22"}'
    printf 'registry=https://mirror.example.com/\n' >"$PROJECT/.npmrc"
  }

  monorepo workspace
  run_sanitize
  workspace_sanitized() {
    succeeded &&
      [[ "$(jq -c '.scripts' "$PROJECT/packages/a/package.json")" == '{"build":"x","test":"x"}' ]] &&
      [[ "$(jq -c '.scripts' "$PROJECT/packages/private/package.json")" == '{"build":"x","test":"x"}' ]] &&
      [[ "$(jq -c '.scripts' "$PROJECT/packages/excluded/package.json")" == '{"prepare":"x"}' ]] &&
      test ! -e "$PROJECT/.npmrc" &&
      [[ "$(yq -o=json -I=0 '.' "$PROJECT/pnpm-workspace.yaml")" == '{"packages":["packages/*","!packages/excluded"],"catalog":{"is-number":"^7.0.0"},"catalogs":{"legacy":{"is-number":"^6.0.0"}}}' ]]
  }
  check "monorepo: scripts removed from every listed package, private ones included; the root's .npmrc deleted; pnpm-workspace.yaml keeps only packages and catalogs; a private package's publishConfig and an excluded package are ignored" workspace_sanitized

  # Only the root's .npmrc is supported: one in a package's directory, a
  # private one's included, or between it and the root is rejected, whatever
  # it sets, and left in place.
  npmrc_rejected() {
    rejected "$1" && test -f "$2"
  }
  for nested in packages/a packages packages/private; do
    monorepo "npmrc-${nested//\//-}"
    printf 'registry=https://mirror.example.com/\n' >"$PROJECT/$nested/.npmrc"
    run_sanitize
    check "monorepo: an .npmrc in $nested is rejected, and left in place" \
      npmrc_rejected "::error::\"$nested/.npmrc\" is not supported: only the root's .npmrc is." "$PROJECT/$nested/.npmrc"
  done
  monorepo npmrc-link
  ln -s ../../missing "$PROJECT/packages/a/.npmrc"
  run_sanitize
  check "monorepo: a dangling .npmrc link in a package is rejected" \
    rejected "::error::\"packages/a/.npmrc\" is not supported"
  monorepo npmrc-excluded
  printf 'registry=https://mirror.example.com/\n' >"$PROJECT/packages/excluded/.npmrc"
  run_sanitize
  check "monorepo: an .npmrc in a package pnpm-workspace.yaml excludes is ignored" succeeded

  for manager in '{"packageManager": "pnpm@12.26.0"}' '{"devEngines": {"packageManager": {"name": "pnpm"}}}'; do
    monorepo package-manager
    jq --argjson manager "$manager" '. + $manager' "$PROJECT/packages/a/package.json" >"$WORK/manifest"
    mv "$WORK/manifest" "$PROJECT/packages/a/package.json"
    run_sanitize
    check "monorepo: a package that names a package manager ($manager) is rejected" \
      rejected '::error::"packages/a/package.json" sets "packageManager" or "devEngines.packageManager".'
  done

  # pnpm would use these instead of the root's file.
  for nested in packages/a packages packages/private; do
    monorepo "nested-${nested//\//-}"
    printf 'catalog:\n  is-number: ^1.0.0\n' >"$PROJECT/$nested/pnpm-workspace.yaml"
    run_sanitize
    check "monorepo: a pnpm-workspace.yaml in $nested is rejected" \
      rejected "::error::\"$nested/pnpm-workspace.yaml\" is not supported"
  done
  monorepo nested-link
  ln -s ../../missing.yaml "$PROJECT/packages/a/pnpm-workspace.yaml"
  run_sanitize
  check "monorepo: a dangling pnpm-workspace.yaml link in a package is rejected" \
    rejected "::error::\"packages/a/pnpm-workspace.yaml\" is not supported"

  # An alias whose anchor is in a dropped setting.
  project anchors 'x-versions: &is-number ^7.0.0
packages:
  - packages/*
catalog:
  is-number: *is-number'
  package packages/a '{"name": "@test/a", "version": "1.0.0"}'
  run_sanitize
  anchors_resolved() {
    succeeded && [[ "$(yq -o=json -I=0 '.' "$PROJECT/pnpm-workspace.yaml")" == '{"packages":["packages/*"],"catalog":{"is-number":"^7.0.0"}}' ]]
  }
  check "monorepo: aliases are resolved in the rewritten pnpm-workspace.yaml" anchors_resolved

  # workspaces.sh supports only exact paths and `<dir>/*`.
  for pattern in 'packages/{a,b}' 'packages/**' '*'; do
    monorepo bad-pattern
    printf 'packages:\n  - "%s"\n' "$pattern" >"$PROJECT/pnpm-workspace.yaml"
    run_sanitize
    check "monorepo: pattern '$pattern', which workspaces.sh doesn't support, is rejected" \
      rejected "Unsupported workspace pattern '$pattern' in "
  done
fi

if ((failures > 0)); then
  echo "$failures failure(s)"
  exit 1
fi
echo "All tests passed."
