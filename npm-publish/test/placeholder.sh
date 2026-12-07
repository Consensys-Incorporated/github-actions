#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Tests scripts/publish-placeholder.sh and scripts/deprecate-placeholder.sh
# with `npm` replaced by test/shims/npm, which keeps a fake registry in files
# and records what it publishes and deprecates.
#
# Usage: test/placeholder.sh

set -euo pipefail

ACTION_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PUBLISH="$ACTION_DIR/scripts/publish-placeholder.sh"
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

# registry <json>: sets the fake registry.
registry() {
  echo "$1" >"$WORK/registry.json"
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

# --- publish-placeholder.sh

registry '{}'
run "$PUBLISH" y -- a b
check "publish: new packages are published, in order" succeeded $'publish --registry\npublish --registry'
check "publish: says to run deprecate-placeholder.sh next" \
  grep -qF "deprecate-placeholder.sh with the same arguments" <<<"$LOG"

placeholder_contents() {
  [[ "$(head -n 1 "$WORK/log")" == 'publish --registry https://registry.npmjs.org --@test:registry=https://registry.npmjs.org --access public --tag latest --provenance=false {"name":"@test/a","version":"0.0.0","description":"Placeholder. Does a.","license":"MIT","repository":{"type":"git","url":"https://github.com/o/r.git"}} [files=README.md package.json ]' ]]
}
check "publish: registry pinned, public, only name, version, description, license and repository; no scripts" placeholder_contents
check "publish: placeholder without a description, license or repository" \
  grep -qF 'publish --registry https://registry.npmjs.org --access public --tag latest --provenance=false {"name":"b","version":"0.0.0","description":"Placeholder."}' "$WORK/log"

run "$PUBLISH" y -- a b
not_asked() {
  succeeded "" && ! grep -qF "Continue?" <<<"$LOG"
}
check "publish: 0.0.0 already on npm, with the stub: skipped, without asking" not_asked
check "publish: 0.0.0 already on npm: listed as on npm" grep -qF "@test/a (on npm)" <<<"$LOG"

# Only the registry's stub (the publish failed, or isn't visible yet):
# published. npm refuses it if 0.0.0 is there after all.
registry '{"@test/a": {"0.0.0-stage": {"stub": true}}}'
run "$PUBLISH" y -- a
check "publish: only the stub on npm: published" succeeded "publish --registry"

# A placeholder followed by a release: still skipped, so a rerun goes on.
registry '{"@test/a": {"0.0.0": {"description": "Placeholder."}, "1.0.0": {}}}'
run "$PUBLISH" y -- a b
skipped_on_npm() {
  succeeded "publish --registry" && grep -qF "@test/a (on npm)" <<<"$LOG"
}
check "publish: placeholder and a later release on npm: skipped, the others published" skipped_on_npm

registry '{"@test/a": {"1.0.0": {}}}'
run "$PUBLISH" y -- b a
check "publish: versions on npm but no 0.0.0: refused, nothing done" \
  nothing_done "@test/a has versions on npm but no 0.0.0 placeholder"

# A failed lookup inside a test must still stop the script.
registry '{"@test/a": {"0.0.0": {"description": "Placeholder."}}}'
run "$PUBLISH" y SHIM_FAIL_VIEW=@test/a@0.0.0 -- a
lookup_failed() {
  nothing_done "npm error code E500" && ! grep -qF "isn't a placeholder" <<<"$LOG"
}
check "publish: the placeholder lookup fails: fails with npm's error, nothing done" lookup_failed

# Any 0.0.0-stage counts as the stub, as in the action's never-published.sh.
registry '{"@test/a": {"0.0.0-stage": {}}}'
run "$PUBLISH" y -- a
check "publish: a 0.0.0-stage not marked as a stub: counts as the stub, published" \
  succeeded "publish --registry"

# npm shows a restricted package only to a user who can read it, so the lookup
# must be made logged in.
registry '{"@test/a": {"1.0.0": {}}}'
echo "@test/a" >"$WORK/restricted"
run "$PUBLISH" y -- a
check "publish: a restricted package on npm, visible only when logged in: refused" \
  nothing_done "@test/a has versions on npm but no 0.0.0 placeholder"
: >"$WORK/restricted"

registry '{"@test/a": {"0.0.0": {"description": "A real release."}}}'
run "$PUBLISH" y -- a
check "publish: a 0.0.0 on npm that isn't a placeholder: refused, nothing done" \
  nothing_done "@test/a@0.0.0 on npm isn't a placeholder"

# Moments after a publish, npm may list 0.0.0 among the versions and still
# answer E404 for it: not published again, listed, and the others go on.
registry '{"@test/a": {"0.0.0-stage": {"stub": true}, "0.0.0": {"description": "Placeholder."}}}'
run "$PUBLISH" y SHIM_STALE_VIEW=@test/a@0.0.0 -- a b
publish_stale() {
  ((STATUS == 1)) && [[ "$(grep -o '"name":"[^"]*"' "$WORK/log")" == '"name":"b"' ]] &&
    grep -qF "@test/a (not visible yet)" <<<"$LOG" && grep -qx '  @test/a' <<<"$LOG" &&
    grep -qF "can't look it up yet, so they weren't published" <<<"$LOG" &&
    grep -qF "in a few minutes" <<<"$LOG" && ! grep -qF "isn't a placeholder" <<<"$LOG" &&
    ! grep -qF "Done." <<<"$LOG"
}
check "publish: 0.0.0 listed but not found yet: not published, listed, the others published, fails" \
  publish_stale
registry '{"@test/a": {"0.0.0": {"description": "Placeholder."}}}'
run "$PUBLISH" y SHIM_STALE_VIEW=@test/a@0.0.0 -- a
publish_stale_only() {
  ((STATUS == 1)) && commands_are "" && ! grep -qF "Continue?" <<<"$LOG" &&
    grep -qx '  @test/a' <<<"$LOG" && grep -qF "Nothing to publish." <<<"$LOG"
}
check "publish: only a 0.0.0 not found yet: nothing published, without asking, fails" publish_stale_only
registry '{"@test/a": {"0.0.0": {"description": "Placeholder."}}}'
run "$PUBLISH" y SHIM_STALE_VIEW=@test/a@0.0.0 SHIM_FAIL_PUBLISH=b -- a b
publish_stale_and_failed() {
  ((STATUS == 1)) && commands_are "" && grep -qF "can't look it up yet" <<<"$LOG" &&
    grep -qx '  @test/a' <<<"$LOG" && grep -qF "These packages failed:" <<<"$LOG" && grep -qx '  b' <<<"$LOG"
}
check "publish: one 0.0.0 not found yet, another publish fails: both listed, fails" publish_stale_and_failed
registry '{"@test/a": {"0.0.0": {"description": "A real release."}}, "b": {"0.0.0": {"description": "Placeholder."}}}'
run "$PUBLISH" y SHIM_STALE_VIEW=b@0.0.0 -- b a
check "publish: one 0.0.0 not found yet, another that isn't a placeholder: refused, nothing done" \
  nothing_done "@test/a@0.0.0 on npm isn't a placeholder"

registry '{"!error": {}}'
run "$PUBLISH" y -- a
check "publish: an npm lookup error other than E404: fails with npm's error, nothing done" \
  nothing_done "npm error code E500"

registry '{}'
run "$PUBLISH" y SHIM_LOGGED_IN= -- a
check "publish: not logged in: refused, nothing done" nothing_done "not logged in"
mkdir -p "$WORK/o'brien"
run "$PUBLISH" n "TMPDIR=$WORK/o'brien" -- a
quoted_removed() {
  [[ -z "$(ls -A "$WORK/o'brien")" ]]
}
check "publish: a temporary directory with a quote in its path: removed" quoted_removed
run "$PUBLISH" y -- a private
check "publish: private package: refused, nothing done" nothing_done "@test/private"
run "$PUBLISH" y -- a restricted
check "publish: restricted package: refused, nothing done" nothing_done "@test/restricted"
run "$PUBLISH" y -- tilde
check "publish: name with ~: refused, nothing done" nothing_done "invalid package name"
run "$PUBLISH" y -- a a
check "publish: package given twice: refused, nothing done" nothing_done "@test/a is given twice"
run "$PUBLISH" y -- missing
check "publish: directory without package.json: refused" nothing_done "missing/package.json not found"
run "$PUBLISH" n -- a
check "publish: answer n: nothing done" nothing_done "Nothing done."
run "$PUBLISH" none -- a
check "publish: no stdin: fails with a message, nothing done" nothing_done "no answer"

run "$PUBLISH" y SHIM_FAIL_PUBLISH=@test/a -- a b
publish_failed() {
  ((STATUS != 0)) && commands_are "publish --registry" && grep -qx '  @test/a' <<<"$LOG" &&
    grep -qF 'Run the script again' <<<"$LOG" && grep -qF 'may not be visible yet' <<<"$LOG"
}
check "publish: fails for one package: the others go on, the failure is listed" publish_failed
run "$PUBLISH" y -- a b
check "publish: running again after a failure: publishes only the rest" succeeded "publish --registry"

# --- deprecate-placeholder.sh

# Published, not visible yet: listed, and running again later finishes the
# job.
registry '{"@test/a": {"0.0.0-stage": {"stub": true}}, "b": {"0.0.0-stage": {"stub": true}}}'
run "$DEPRECATE" y -- a b
not_on_npm() {
  ((STATUS != 0)) && commands_are "" && grep -qx '  @test/a' <<<"$LOG" && grep -qx '  b' <<<"$LOG" &&
    grep -qF "have no 0.0.0 on npm yet" <<<"$LOG"
}
check "deprecate: 0.0.0 not visible yet: listed, nothing done" not_on_npm

# Moments after a publish, npm may list 0.0.0 among the versions and still
# answer E404 for it: listed as not on npm yet, and the others go on.
registry '{"@test/a": {"0.0.0-stage": {"stub": true}, "0.0.0": {"description": "Placeholder."}},
  "b": {"0.0.0": {"description": "Placeholder."}}}'
run "$DEPRECATE" y SHIM_STALE_VIEW=@test/a@0.0.0 -- a b
deprecate_stale() {
  ((STATUS == 1)) && [[ "$(cat "$WORK/log")" == "deprecate b@0.0.0" ]] &&
    grep -qF "@test/a (not on npm)" <<<"$LOG" && grep -qx '  @test/a' <<<"$LOG" &&
    grep -qF "have no 0.0.0 on npm yet" <<<"$LOG" && ! grep -qF "isn't a placeholder" <<<"$LOG" &&
    ! deprecated @test/a 0.0.0 && ! deprecated @test/a 0.0.0-stage && deprecated b 0.0.0
}
check "deprecate: 0.0.0 listed but not found yet: listed, the others deprecated, fails" deprecate_stale
registry '{"@test/a": {"0.0.0": {"description": "A real release."}}, "b": {"0.0.0": {"description": "Placeholder."}}}'
run "$DEPRECATE" y SHIM_STALE_VIEW=b@0.0.0 -- b a
check "deprecate: one 0.0.0 not found yet, another that isn't a placeholder: refused, nothing done" \
  nothing_done "@test/a@0.0.0 on npm isn't a placeholder"

registry '{}'
run "$PUBLISH" y -- a b
run "$DEPRECATE" y -- a b
one_call_each() {
  ((STATUS == 0)) &&
    [[ "$(cat "$WORK/log")" == $'deprecate @test/a@0.0.0-stage || 0.0.0\ndeprecate b@0.0.0-stage || 0.0.0' ]]
}
check "deprecate: published: 0.0.0 and the stub deprecated in one call per package" one_call_each
all_deprecated() {
  deprecated @test/a 0.0.0 && deprecated @test/a 0.0.0-stage && deprecated b 0.0.0
}
check "deprecate: with the placeholder message" all_deprecated
check "deprecate: links each package's trusted publisher settings" \
  grep -qF 'https://www.npmjs.com/package/@test/a/access' <<<"$LOG"

run "$DEPRECATE" y -- a b
check "deprecate: already deprecated: skipped, without asking" not_asked

# Only one of the two deprecated: only the other one is.
jq '.["@test/a"]["0.0.0"].deprecated = null' "$WORK/registry.json" >"$WORK/registry.json.new"
mv "$WORK/registry.json.new" "$WORK/registry.json"
run "$DEPRECATE" y -- a
check "deprecate: stub already deprecated: only 0.0.0" succeeded "deprecate @test/a@0.0.0"

# A placeholder may have no stub. Other versions don't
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
