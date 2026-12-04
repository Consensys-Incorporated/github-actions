#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Tests scripts/stage-placeholder.sh and scripts/deprecate-placeholder.sh with
# `npm` replaced by test/shims/npm, which keeps a fake registry in files and
# records what it stages and deprecates.
#
# Usage: test/placeholder.sh

set -euo pipefail

ACTION_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STAGE="$ACTION_DIR/scripts/stage-placeholder.sh"
DEPRECATE="$ACTION_DIR/scripts/deprecate-placeholder.sh"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/npm-placeholder-test.XXXXXX")"
SHIMS="$WORK/shims"
failures=0

# The shim keeps its state in the directory above its own.
mkdir -p "$SHIMS"
cp "$ACTION_DIR/test/shims/npm" "$SHIMS/npm"
: >"$WORK/restricted"

MESSAGE="Placeholder published to set up trusted publishing. It contains no code; install a later version."

# Package directories.
REPO="$WORK/repo"
mkdir -p "$REPO/a" "$REPO/b" "$REPO/private" "$REPO/restricted" "$REPO/tilde"
jq -n '{name: "@test/a", version: "1.0.0", description: "Does a.", license: "MIT",
  repository: {type: "git", url: "https://github.com/o/r.git"},
  scripts: {prepublishOnly: "touch ran"}, dependencies: {x: "1"}}' >"$REPO/a/package.json"
echo '{"name": "b", "version": "2.0.0"}' >"$REPO/b/package.json"
echo '{"name": "@test/private", "private": true}' >"$REPO/private/package.json"
echo '{"name": "@test/restricted", "publishConfig": {"access": "restricted"}}' >"$REPO/restricted/package.json"
echo '{"name": "@test/til~de"}' >"$REPO/tilde/package.json"
# An .npmrc in the repository must not apply.
echo "registry=https://example.invalid/" >"$REPO/a/.npmrc"

# registry <json>: sets the fake registry, and clears what is staged.
registry() {
  echo "$1" >"$WORK/registry.json"
  echo '[]' >"$WORK/staged.json"
}

# approve: moves every staged version to the registry, as approving on
# npmjs.com would.
approve() {
  jq --slurpfile staged "$WORK/staged.json" 'reduce $staged[0][] as $s (.;
    .[$s.packageName][$s.version] = {description: "Placeholder."})' \
    "$WORK/registry.json" >"$WORK/registry.json.new"
  mv "$WORK/registry.json.new" "$WORK/registry.json"
  echo '[]' >"$WORK/staged.json"
}

# run <script> <answer> [VAR=value...] -- <dirs>: runs <script> with <answer>
# on stdin ("none" for no stdin), from the repository, logged in unless
# SHIM_LOGGED_IN= is given.
run() {
  local script="$1" answer="$2"
  shift 2
  local -a vars=()
  while [[ "$1" != "--" ]]; do
    vars+=("$1")
    shift
  done
  shift
  : >"$WORK/log"
  set +e
  if [[ "$answer" == "none" ]]; then
    LOG="$(cd "$REPO" && env SHIM_LOGGED_IN=1 "${vars[@]+"${vars[@]}"}" PATH="$SHIMS:$PATH" "$script" "$@" 2>&1 </dev/null)"
  else
    LOG="$(cd "$REPO" && env SHIM_LOGGED_IN=1 "${vars[@]+"${vars[@]}"}" PATH="$SHIMS:$PATH" "$script" "$@" 2>&1 <<<"$answer")"
  fi
  STATUS=$?
  set -e
}

check() {
  local name="$1"
  shift
  if "$@"; then
    echo "ok - $name"
  else
    echo "not ok - $name"
    while IFS= read -r line; do echo "    $line"; done <<<"$LOG"
    echo "    npm log:"
    while IFS= read -r line; do echo "      $line"; done <"$WORK/log"
    failures=$((failures + 1))
  fi
}

# commands_are <lines>: the shim's log, up to each line's second word.
commands_are() {
  [[ "$(grep -o '^[a-z]* [^ ]*' "$WORK/log" || true)" == "$1" ]]
}

succeeded() {
  ((STATUS == 0)) && commands_are "$1"
}

nothing_done() {
  ((STATUS != 0)) && [[ ! -s "$WORK/log" ]] && grep -qF -- "$1" <<<"$LOG"
}

deprecated() {
  [[ "$(jq -r --arg name "$1" --arg version "$2" '.[$name][$version].deprecated' "$WORK/registry.json")" == "$MESSAGE" ]]
}

# --- stage-placeholder.sh

registry '{}'
run "$STAGE" y -- a b
check "stage: new packages are staged, in order" succeeded $'stage publish\nstage publish'
check "stage: says to approve, then run deprecate-placeholder.sh" \
  grep -qF "deprecate-placeholder.sh with the same arguments" <<<"$LOG"

placeholder_contents() {
  [[ "$(head -n 1 "$WORK/log")" == 'stage publish --registry https://registry.npmjs.org --@test:registry=https://registry.npmjs.org --access public --tag latest --provenance=false {"name":"@test/a","version":"0.0.0","description":"Placeholder. Does a.","license":"MIT","repository":{"type":"git","url":"https://github.com/o/r.git"}} [files=README.md package.json ]' ]]
}
check "stage: registry pinned, public, only name, version, description, license and repository; no scripts" placeholder_contents
check "stage: placeholder without a description, license or repository" \
  grep -qF 'stage publish --registry https://registry.npmjs.org --access public --tag latest --provenance=false {"name":"b","version":"0.0.0","description":"Placeholder."}' "$WORK/log"

run "$STAGE" y -- a b
check "stage: already staged: skipped, nothing to do" succeeded ""
check "stage: already staged: listed as staged" grep -qF "@test/a (staged)" <<<"$LOG"

approve
run "$STAGE" y -- a b
check "stage: 0.0.0 already on npm, with the stub: skipped" succeeded ""
check "stage: 0.0.0 already on npm: listed as on npm" grep -qF "@test/a (on npm)" <<<"$LOG"

# Only the registry's stub (a staged version was rejected): staged again.
registry '{"@test/a": {"0.0.0-stage": {"stub": true}}}'
run "$STAGE" y -- a
check "stage: only the stub on npm: staged" succeeded "stage publish"

# A placeholder followed by a release: still skipped, so a rerun goes on.
registry '{"@test/a": {"0.0.0": {"description": "Placeholder."}, "1.0.0": {}}}'
run "$STAGE" y -- a b
check "stage: placeholder and a later release on npm: skipped, the others staged" \
  eval 'succeeded "stage publish" && grep -qF "@test/a (on npm)" <<<"$LOG"'

registry '{"@test/a": {"1.0.0": {}}}'
run "$STAGE" y -- b a
check "stage: versions on npm but no 0.0.0: refused, nothing done" \
  nothing_done "@test/a has versions on npm other than 0.0.0"

# A rejected version is staged again.
registry '{"@test/a": {"0.0.0-stage": {"stub": true}}}'
echo '[{"packageName": "@test/a", "version": "0.0.0", "status": "rejected"}]' >"$WORK/staged.json"
run "$STAGE" y -- a
check "stage: listed as rejected by npm stage list: staged again" succeeded "stage publish"

# A failed lookup inside a test must still stop the script.
registry '{"@test/a": {"0.0.0-stage": {"stub": true}}}'
run "$STAGE" y SHIM_FAIL_VIEW=@test/a@0.0.0-stage -- a
check "stage: the stub lookup fails: fails with npm's error, nothing done" nothing_done "npm error code E500"
registry '{"@test/a": {"0.0.0": {"description": "Placeholder."}}}'
run "$STAGE" y SHIM_FAIL_VIEW=@test/a@0.0.0 -- a
check "stage: the placeholder lookup fails: fails with npm's error, nothing done" \
  eval 'nothing_done "npm error code E500" && ! grep -qF "isn'"'"'t a placeholder" <<<"$LOG"'

# A 0.0.0-stage that isn't the registry's stub is a version like any other.
registry '{"@test/a": {"0.0.0-stage": {}}}'
run "$STAGE" y -- a
check "stage: a 0.0.0-stage that isn't a stub: refused, nothing done" \
  nothing_done "@test/a has versions on npm other than 0.0.0"

# npm shows a restricted package only to a user who can read it, so the lookup
# must be made logged in.
registry '{"@test/a": {"1.0.0": {}}}'
echo "@test/a" >"$WORK/restricted"
run "$STAGE" y -- a
check "stage: a restricted package on npm, visible only when logged in: refused" \
  nothing_done "@test/a has versions on npm other than 0.0.0"
: >"$WORK/restricted"

registry '{"@test/a": {"0.0.0": {"description": "A real release."}}}'
run "$STAGE" y -- a
check "stage: a 0.0.0 on npm that isn't a placeholder: refused, nothing done" \
  nothing_done "@test/a@0.0.0 on npm isn't a placeholder"

registry '{"!error": {}}'
run "$STAGE" y -- a
check "stage: an npm lookup error other than E404: fails with npm's error, nothing done" \
  nothing_done "npm error code E500"

registry '{}'
run "$STAGE" y SHIM_LOGGED_IN= -- a
check "stage: not logged in: refused, nothing done" nothing_done "not logged in"
run "$STAGE" y SHIM_NPM_VERSION=11.14.1 -- a
check "stage: npm older than 11.15.0: refused, nothing done" nothing_done "npm 11.15.0 or later is required"
run "$STAGE" y "SHIM_NPM_VERSION=Now using node v22" -- a
check "stage: npm --version prints something else: refused, nothing done" nothing_done "npm 11.15.0 or later is required"
mkdir -p "$WORK/o'brien"
run "$STAGE" n "TMPDIR=$WORK/o'brien" -- a
check "stage: a temporary directory with a quote in its path: removed" eval '[[ -z "$(ls -A "$WORK/o'"'"'brien")" ]]'
run "$STAGE" y -- a private
check "stage: private package: refused, nothing done" nothing_done "@test/private"
run "$STAGE" y -- a restricted
check "stage: restricted package: refused, nothing done" nothing_done "@test/restricted"
run "$STAGE" y -- tilde
check "stage: name with ~: refused, nothing done" nothing_done "invalid package name"
run "$STAGE" y -- a a
check "stage: package given twice: refused, nothing done" nothing_done "@test/a is given twice"
run "$STAGE" y -- missing
check "stage: directory without package.json: refused" nothing_done "missing/package.json not found"
run "$STAGE" n -- a
check "stage: answer n: nothing done" nothing_done "Nothing done."
run "$STAGE" none -- a
check "stage: no stdin: fails with a message, nothing done" nothing_done "no answer"

run "$STAGE" y SHIM_FAIL_STAGE=@test/a -- a b
stage_failed() {
  ((STATUS != 0)) && commands_are "stage publish" && grep -qx '  @test/a' <<<"$LOG" &&
    grep -qF 'Run the script again' <<<"$LOG"
}
check "stage: fails for one package: the others go on, the failure is listed" stage_failed
run "$STAGE" y -- a b
check "stage: running again after a failure: stages only the rest" succeeded "stage publish"

# --- deprecate-placeholder.sh

# Staged, not approved: listed, and running again later finishes the job.
registry '{}'
run "$STAGE" y -- a b
run "$DEPRECATE" y -- a b
not_on_npm() {
  ((STATUS != 0)) && commands_are "" && grep -qx '  @test/a' <<<"$LOG" && grep -qx '  b' <<<"$LOG" &&
    grep -qF "have no 0.0.0 on npm yet" <<<"$LOG"
}
check "deprecate: not approved yet: listed, nothing done" not_on_npm

approve
run "$DEPRECATE" y -- a b
one_call_each() {
  ((STATUS == 0)) &&
    [[ "$(cat "$WORK/log")" == $'deprecate @test/a@0.0.0-stage || 0.0.0\ndeprecate b@0.0.0-stage || 0.0.0' ]]
}
check "deprecate: approved: 0.0.0 and the stub deprecated in one call per package" one_call_each
all_deprecated() {
  deprecated @test/a 0.0.0 && deprecated @test/a 0.0.0-stage && deprecated b 0.0.0
}
check "deprecate: with the placeholder message" all_deprecated
check "deprecate: links each package's trusted publisher settings" \
  grep -qF 'https://www.npmjs.com/package/@test/a/access' <<<"$LOG"

not_asked() {
  succeeded "" && ! grep -qF "Continue?" <<<"$LOG"
}
run "$DEPRECATE" y -- a b
check "deprecate: already deprecated: skipped, without asking" not_asked

# Only one of the two deprecated: only the other one is.
jq '.["@test/a"]["0.0.0"].deprecated = null' "$WORK/registry.json" >"$WORK/registry.json.new"
mv "$WORK/registry.json.new" "$WORK/registry.json"
run "$DEPRECATE" y -- a
check "deprecate: stub already deprecated: only 0.0.0" succeeded "deprecate @test/a@0.0.0"

# A placeholder published without staging has no stub. Other versions don't
# matter: the placeholder is still deprecated.
registry "{\"b\": {\"0.0.0\": {\"description\": \"Placeholder.\"}, \"1.0.0\": {}}}"
run "$DEPRECATE" y -- b
check "deprecate: no stub, a later release: only 0.0.0" succeeded "deprecate b@0.0.0"

# The deprecation message differs: deprecated again.
registry "{\"b\": {\"0.0.0\": {\"description\": \"Placeholder.\", \"deprecated\": \"Other.\"}}}"
run "$DEPRECATE" y -- b
check "deprecate: deprecated with another message: deprecated again" succeeded "deprecate b@0.0.0"

registry '{"@test/a": {"0.0.0": {"description": "A real release."}}}'
run "$DEPRECATE" y -- b a
check "deprecate: a 0.0.0 on npm that isn't a placeholder: refused, nothing done" \
  nothing_done "@test/a@0.0.0 on npm isn't a placeholder"

registry '{"@test/a": {"1.0.0": {}}}'
run "$DEPRECATE" y -- a
check "deprecate: versions on npm but no 0.0.0: refused, nothing done" \
  nothing_done "@test/a has versions on npm but no 0.0.0 placeholder"

registry '{"!error": {}}'
run "$DEPRECATE" y -- a
check "deprecate: an npm lookup error other than E404: fails, nothing done" \
  nothing_done "npm error code E500"
registry '{"b": {"0.0.0": {"description": "Placeholder."}}}'
run "$DEPRECATE" y SHIM_FAIL_VIEW=b@0.0.0 -- b
check "deprecate: a version lookup fails: fails with npm's error, nothing done" nothing_done "npm error code E500"
run "$DEPRECATE" y SHIM_NPM_VERSION=10.9.0 -- b
check "deprecate: any npm version" succeeded "deprecate b@0.0.0"

registry '{"b": {"0.0.0": {"description": "Placeholder."}}}'
run "$DEPRECATE" y SHIM_LOGGED_IN= -- b
check "deprecate: not logged in: refused, nothing done" nothing_done "not logged in"
run "$DEPRECATE" n -- b
check "deprecate: answer n: nothing done" nothing_done "Nothing done."
run "$DEPRECATE" y -- b private
check "deprecate: private package: refused, nothing done" nothing_done "@test/private"

registry '{"@test/a": {"0.0.0": {"description": "Placeholder."}}, "b": {"0.0.0": {"description": "Placeholder."}}}'
run "$DEPRECATE" y SHIM_FAIL_DEPRECATE=@test/a -- a b
deprecate_failed() {
  ((STATUS != 0)) && commands_are "deprecate b@0.0.0" && grep -qx '  @test/a' <<<"$LOG" &&
    grep -qF 'Run the script again' <<<"$LOG"
}
check "deprecate: fails for one package: the others go on, the failure is listed" deprecate_failed
run "$DEPRECATE" y -- a b
check "deprecate: running again after a failure: deprecates only the rest" succeeded "deprecate @test/a@0.0.0"

rm -rf -- "$WORK"
if ((failures > 0)); then
  echo "$failures failure(s)"
  exit 1
fi
echo "All tests passed."
