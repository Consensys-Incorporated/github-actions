#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Tests scripts/configure-trusted-publisher.sh with `npm` replaced by
# test/shims/npm, which keeps a fake registry and trusted publisher
# configurations in files, and `sleep` replaced by a shim that only logs.
#
# Usage: test/trusted-publisher.sh

set -euo pipefail

ACTION_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ACTION_DIR/scripts/configure-trusted-publisher.sh"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/npm-trusted-publisher-test.XXXXXX")"
SHIMS="$WORK/shims"
failures=0

# The npm shim keeps its state in the directory above its own.
mkdir -p "$SHIMS"
cp "$ACTION_DIR/test/shims/npm" "$SHIMS/npm"
printf '#!/usr/bin/env bash\necho "sleep $*" >>"%s/log"\n' "$WORK" >"$SHIMS/sleep"
chmod +x "$SHIMS/sleep"
: >"$WORK/restricted"

# Package directories, in a git repository with the workflow.
REPO="$WORK/repo"
mkdir -p "$REPO/.github/workflows" "$REPO/a" "$REPO/b" "$REPO/c" "$REPO/other" "$REPO/gitlab" \
  "$REPO/none" "$REPO/private"
git -C "$REPO" init -q
: >"$REPO/.github/workflows/release.yml"
jq -n '{name: "@test/a", repository: {type: "git", url: "git+https://github.com/o/r.git"}}' >"$REPO/a/package.json"
echo '{"name": "b", "repository": "github:o/r"}' >"$REPO/b/package.json"
echo '{"name": "c", "repository": {"url": "git@github.com:o/r.git"}}' >"$REPO/c/package.json"
echo '{"name": "other", "repository": "https://github.com/x/y"}' >"$REPO/other/package.json"
echo '{"name": "gitlab", "repository": "https://gitlab.com/o/r"}' >"$REPO/gitlab/package.json"
echo '{"name": "none"}' >"$REPO/none/package.json"
echo '{"name": "private", "private": true, "repository": "o/r"}' >"$REPO/private/package.json"
echo "registry=https://example.invalid/" >"$REPO/a/.npmrc"

PLACEHOLDER='{"0.0.0": {"description": "Placeholder."}}'
registry() {
  jq -n --argjson p "$PLACEHOLDER" '{"@test/a": $p, b: $p, c: $p, other: $p, gitlab: $p, none: $p}' \
    >"$WORK/registry.json"
}
registry
echo '{}' >"$WORK/trust.json"

# run <answer> [VAR=value...] -- <arguments>: runs the script with <answer> on
# stdin, from the repository, logged in.
run() {
  local answer="$1"
  shift
  local -a vars=()
  while [[ "$1" != "--" ]]; do
    vars+=("$1")
    shift
  done
  shift
  : >"$WORK/log"
  set +e
  LOG="$(cd "$REPO" && env SHIM_LOGGED_IN=1 "${vars[@]+"${vars[@]}"}" PATH="$SHIMS:$PATH" "$SCRIPT" "$@" 2>&1 <<<"$answer")"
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

log_is() {
  [[ "$(cat "$WORK/log")" == "$1" ]]
}

nothing_done() {
  ((STATUS != 0)) && [[ ! -s "$WORK/log" ]] && grep -qF -- "$1" <<<"$LOG"
}

ARGS=(--workflow release.yml --environment npm-publish)

run y -- "${ARGS[@]}" a b c
created() {
  ((STATUS == 0)) && log_is "$(printf '%s\n' \
    "trust github @test/a o/r release.yml npm-publish" "sleep 2" \
    "trust github b o/r release.yml npm-publish" "sleep 2" \
    "trust github c o/r release.yml npm-publish")"
}
check "new configurations: created in order, 2 seconds apart, from each URL form" created
stage_only() {
  jq -e '[.[][] | .permissions == ["createStagedPackage"]] | all' "$WORK/trust.json" >/dev/null
}
check "new configurations: stage-only" stage_only
check "new configurations: explains the 5-minute 2FA skip" grep -qF "for the next 5 minutes" <<<"$LOG"
no_warning() {
  ! grep -qF warning <<<"$LOG"
}
check "the workflow exists: no warning" no_warning

run y -- "${ARGS[@]}" a b c
not_asked() {
  ((STATUS == 0)) && [[ ! -s "$WORK/log" ]] && grep -qF "Nothing to configure." <<<"$LOG" &&
    ! grep -qF "Continue?" <<<"$LOG"
}
check "matching configurations: skipped, without asking" not_asked
check "matching configurations: notes that an expired one can't be told apart" \
  grep -qF "can't tell an expired one" <<<"$LOG"

# Repositories are compared exactly, case included. A configuration that
# differs in more than its permissions isn't marked as publishing without
# staging.
jq '.["@test/a"][0] |= (.repository = "O/R" | .permissions = ["createPackage", "createStagedPackage"])' \
  "$WORK/trust.json" >"$WORK/trust.json.new"
mv "$WORK/trust.json.new" "$WORK/trust.json"
run y -- "${ARGS[@]}" a
case_differs() {
  ((STATUS != 0)) && [[ ! -s "$WORK/log" ]] && grep -qF "O/R" <<<"$LOG" && grep -qF "npm trust revoke" <<<"$LOG" &&
    ! grep -qF "without staging" <<<"$LOG"
}
check "a configuration whose repository differs only in case: differs" case_differs

# A configuration that differs is listed and left alone; the others go on.
jq -n '{"@test/a": [{id: "1", type: "github", repository: "o/r", file: "other.yml",
  environment: "npm-publish", permissions: ["createPackage"]}],
  c: [{id: "2", type: "github", repository: "o/r", file: "release.yml",
  environment: "npm-publish", permissions: ["createPackage"]}]}' >"$WORK/trust.json"
run y -- "${ARGS[@]}" a b c
differs() {
  ((STATUS != 0)) && log_is "trust github b o/r release.yml npm-publish" &&
    grep -qF "  @test/a" <<<"$LOG" && grep -qF "other.yml" <<<"$LOG" && grep -qF "(id 1)" <<<"$LOG" &&
    grep -qF "  c" <<<"$LOG" && grep -qF "permissions: createPackage (id 2) *" <<<"$LOG" &&
    ! grep -qF "(id 1) *" <<<"$LOG" && grep -qF "npm trust revoke" <<<"$LOG"
}
check "configurations that differ (workflow, permissions): listed with their id, left alone" differs

# A configuration that also allows publishing without staging isn't stage-only.
cp "$WORK/trust.json" "$WORK/trust.json.saved"
jq -n '{"@test/a": [{id: "3", type: "github", repository: "o/r", file: "release.yml",
  environment: "npm-publish", permissions: ["createPackage", "createStagedPackage"]}],
  c: [{id: "5", type: "github", repository: "o/r", file: "release.yml",
  environment: "npm-publish", permissions: ["createPackage"]}]}' >"$WORK/trust.json"
run y -- "${ARGS[@]}" a c
also_direct() {
  ((STATUS != 0)) && grep -qF "permissions: createPackage, createStagedPackage (id 3) *" <<<"$LOG" &&
    grep -qF "permissions: createPackage (id 5) *" <<<"$LOG" &&
    grep -qF "* Matches, except that it allows publishing without staging, so the workflow's OIDC" <<<"$LOG" &&
    grep -qF "token could skip the approval on npm. Revoke it and run this script again to require" <<<"$LOG"
}
check "a configuration that also allows direct publishing: differs" also_direct
check "configurations that allow publishing without staging: explained once" \
  [ "$(grep -cF "allows publishing without staging" <<<"$LOG")" == 1 ]
mv "$WORK/trust.json.saved" "$WORK/trust.json"
run y -- "${ARGS[@]}" a b c
differs_only() {
  ((STATUS != 0)) && [[ ! -s "$WORK/log" ]] && grep -qF "npm trust revoke" <<<"$LOG"
}
check "only configurations that differ: nothing to do, fails" differs_only

# A configuration that matches except for the environment differs.
jq -n '{"@test/a": [{id: "4", type: "github", repository: "o/r", file: "release.yml",
  environment: "production", permissions: ["createStagedPackage"]}],
  c: [{id: "6", type: "github", repository: "o/r", file: "release.yml",
  environment: "production", permissions: ["createPackage", "createStagedPackage"]}]}' >"$WORK/trust.json"
run y -- "${ARGS[@]}" a b c
env_differs() {
  ((STATUS != 0)) && log_is "trust github b o/r release.yml npm-publish" &&
    grep -qF "  @test/a" <<<"$LOG" &&
    grep -qF "environment: production permissions: createStagedPackage (id 4)" <<<"$LOG" &&
    grep -qF "environment: production permissions: createPackage, createStagedPackage (id 6)" <<<"$LOG" &&
    jq -e '(.["@test/a"] | length == 1 and .[0].id == "4") and (.c | length == 1 and .[0].id == "6")' \
      "$WORK/trust.json" >/dev/null &&
    ! grep -qF "without staging" <<<"$LOG" && grep -qF "npm trust revoke" <<<"$LOG"
}
check "a configuration whose environment differs: listed with its id, left alone" env_differs

echo '{}' >"$WORK/trust.json"
run y SHIM_FAIL_TRUST=b -- "${ARGS[@]}" a b c
one_failed() {
  ((STATUS != 0)) && [[ "$(grep -c '^trust github' "$WORK/log")" == 2 ]] && grep -qx '  b' <<<"$LOG" &&
    grep -qF "Run the script again" <<<"$LOG"
}
check "one package fails: the others go on, the failure is listed" one_failed
run y -- "${ARGS[@]}" a b c
check "running again after a failure: configures only the rest" \
  log_is "trust github b o/r release.yml npm-publish"

echo '{}' >"$WORK/trust.json"
run y -- --workflow=release.yml --environment=npm-publish a
check "--option=value form" log_is "trust github @test/a o/r release.yml npm-publish"

echo '{}' >"$WORK/trust.json"
run y -- --workflow publish.yml --environment npm-publish a
missing_workflow() {
  ((STATUS == 0)) && grep -qF "/.github/workflows/publish.yml not found" <<<"$LOG" &&
    log_is "trust github @test/a o/r publish.yml npm-publish"
}
check "a workflow not in .github/workflows: warns, goes on" missing_workflow

# Repository URL forms.
mkdir -p "$REPO/u"
for url in "git+https://github.com/o/r.git#main" "https://GitHub.com/o/r" "https://www.github.com/o/r/" \
  "ssh://user@github.com/o/r.git" "git+ssh://git@github.com/o/r.git" "git@github.com:o/r" "o/r"; do
  jq -n --arg url "$url" '{name: "u", repository: {url: $url}}' >"$REPO/u/package.json"
  jq --argjson p "$PLACEHOLDER" '.u = $p' "$WORK/registry.json" >"$WORK/registry.json.new"
  mv "$WORK/registry.json.new" "$WORK/registry.json"
  echo '{}' >"$WORK/trust.json"
  run y -- "${ARGS[@]}" u
  check "repository $url: o/r" log_is "trust github u o/r release.yml npm-publish"
done
for url in "./packages" "../x" "https://gitlab.com/o/r" "https://github.com/o/r/tree/main" "https://github.com.evil/o/r"; do
  jq -n --arg url "$url" '{name: "u", repository: $url}' >"$REPO/u/package.json"
  run y -- "${ARGS[@]}" u
  check "repository $url: refused" nothing_done "has no GitHub repository"
done

# Repositories that differ only in case are refused.
echo '{"name": "b", "repository": "github:O/R"}' >"$REPO/b/package.json"
echo '{}' >"$WORK/trust.json"
run y -- "${ARGS[@]}" a b
check "repositories that differ only in case: refused, nothing done" \
  nothing_done "b's repository is O/R, but @test/a's is o/r"
echo '{"name": "b", "repository": "github:o/r"}' >"$REPO/b/package.json"

# A failed lookup isn't reported as "not on npm".
echo '{}' >"$WORK/trust.json"
run y SHIM_FAIL_VIEW=@test/a -- "${ARGS[@]}" a
lookup_failed() {
  nothing_done "npm error code E500" && ! grep -qF "isn't on npm" <<<"$LOG"
}
check "the npm lookup fails: fails with npm's error, not as not on npm" lookup_failed

echo '{"name": "restricted", "publishConfig": {"access": "restricted"}, "repository": "o/r"}' >"$REPO/u/package.json"
run y -- "${ARGS[@]}" u
restricted_refused() {
  nothing_done "is restricted. The action publishes only public packages." && ! grep -qF placeholder <<<"$LOG"
}
check "restricted package: refused, without mentioning a placeholder" restricted_refused

echo '{}' >"$WORK/trust.json"
run y -- "${ARGS[@]}" a other
check "repositories differ: refused, nothing done" nothing_done "other's repository is x/y, but @test/a's is o/r"
run y -- "${ARGS[@]}" gitlab
check "not a GitHub repository: refused, nothing done" nothing_done "gitlab (gitlab/package.json) has no GitHub repository"
run y -- "${ARGS[@]}" none
check "no repository: refused, nothing done" nothing_done "none (none/package.json) has no GitHub repository"
run y -- "${ARGS[@]}" private
check "private package: refused, nothing done" nothing_done "private (private/package.json) is private"
echo '{}' >"$WORK/registry.json"
run y -- "${ARGS[@]}" a
check "not on npm: refused, nothing done" nothing_done "@test/a isn't on npm. Publish its placeholder first"
echo '{"@test/a": {"0.0.0-stage": {"stub": true}}}' >"$WORK/registry.json"
run y -- "${ARGS[@]}" a
check "only the stub on npm (placeholder not visible yet): configured" \
  log_is "trust github @test/a o/r release.yml npm-publish"
registry

echo '{}' >"$WORK/trust.json"
run y -- --workflow .github/workflows/release.yml --environment npm-publish a
check "workflow given as a path: refused" nothing_done "--workflow must be a file name"
run y -- --workflow release --environment npm-publish a
check "workflow without .yml: refused" nothing_done "--workflow must be a file name"
run y -- --workflow release.yml a
check "no --environment: usage" nothing_done "Usage: configure-trusted-publisher.sh"
run y -- "${ARGS[@]}"
check "no packages: usage" nothing_done "Usage: configure-trusted-publisher.sh"
run y -- "${ARGS[@]}" --bogus a
check "unknown option: refused" nothing_done "unknown option --bogus"
run y SHIM_NPM_VERSION=11.14.1 -- "${ARGS[@]}" a
check "npm older than 11.15.0: refused" nothing_done "npm 11.15.0 or later is required"
run y "SHIM_NPM_VERSION=Now using node v22" -- "${ARGS[@]}" a
check "npm --version prints something else: refused" nothing_done "npm 11.15.0 or later is required"
run y SHIM_LOGGED_IN= -- "${ARGS[@]}" a
check "not logged in: refused" nothing_done "not logged in"
run n -- "${ARGS[@]}" a
check "answer n: nothing done" nothing_done "Nothing done."

rm -rf -- "$WORK"
if ((failures > 0)); then
  echo "$failures failure(s)"
  exit 1
fi
echo "All tests passed."
