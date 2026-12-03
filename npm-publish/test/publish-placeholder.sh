#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Tests scripts/publish-placeholder.sh with `npm` replaced by a shim that
# keeps a fake registry in a file and records what it publishes and
# deprecates.
#
# Usage: test/publish-placeholder.sh

set -euo pipefail

ACTION_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ACTION_DIR/scripts/publish-placeholder.sh"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/npm-publish-placeholder-test.XXXXXX")"
SHIMS="$WORK/shims"
failures=0

mkdir -p "$SHIMS"

# npm: the registry is $WORK/registry, one <name>@<version> per line, found
# next to the shim (npm view runs with an empty environment). Every command
# fails unless it runs in a directory with its own package.json and no
# .npmrc: npm would otherwise load an .npmrc from a parent directory.
#   view [options] -- <spec> version|versions: as npm, E404 if no match.
#   whoami: prints "tester".
#   publish: adds the package in the current directory to the registry and
#     logs it, with its manifest and files. Fails for $SHIM_FAIL_PUBLISH.
#   deprecate [options] -- <spec> <message>: logs it. Fails for
#     $SHIM_FAIL_DEPRECATE.
cat >"$SHIMS/npm" <<'EOF'
#!/usr/bin/env bash
state="$(dirname "$0")/.."
if [[ ! -f package.json || -e .npmrc ]]; then
  echo "npm shim: $1 run in $PWD, which has no package.json of its own" >&2
  exit 1
fi
command="$1"
shift
case "$command" in
  view)
    while (($# > 0)) && [[ "$1" != "--" ]]; do shift; done
    spec="$2" field="$3"
    if [[ "$spec" == ?*@* ]]; then name="${spec%@*}"; else name="$spec"; fi
    versions="$(grep "^$name@" "$state/registry" | sed 's/.*@//' || true)"
    if [[ "$spec" != "$name" ]]; then
      versions="$(grep -xF -- "${spec#"$name"@}" <<<"$versions" || true)"
    fi
    if [[ -z "$versions" ]]; then
      echo '{"error": {"code": "E404"}}'
      exit 1
    fi
    if [[ "$field" == "versions" ]]; then
      jq -R . <<<"$versions" | jq -s .
    else
      jq -R . <<<"$(tail -n 1 <<<"$versions")"
    fi
    ;;
  whoami)
    echo tester
    ;;
  publish)
    name="$(jq -r .name package.json)"
    if [[ "$name" == "${SHIM_FAIL_PUBLISH:-}" ]]; then
      echo "npm shim: publish of $name fails" >&2
      exit 1
    fi
    echo "$name@$(jq -r .version package.json)" >>"$state/registry"
    echo "publish $* $(jq -c . package.json) [files=$(LC_ALL=C ls -A | tr '\n' ' ')]" >>"$state/log"
    ;;
  deprecate)
    while (($# > 0)) && [[ "$1" != "--" ]]; do shift; done
    if [[ "${2%@*}" == "${SHIM_FAIL_DEPRECATE:-}" ]]; then
      echo "npm shim: deprecate of ${2%@*} fails" >&2
      exit 1
    fi
    echo "deprecate $2" >>"$state/log"
    ;;
  *)
    echo "npm shim: unexpected command $command" >&2
    exit 1
    ;;
esac
EOF
chmod +x "$SHIMS/npm"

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

# run [answer] [VAR=value...] -- <dirs>: runs the script with <answer> on
# stdin ("none" for no stdin), from the repository.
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
  if [[ "$answer" == "none" ]]; then
    LOG="$(cd "$REPO" && env "${vars[@]+"${vars[@]}"}" PATH="$SHIMS:$PATH" "$SCRIPT" "$@" 2>&1 </dev/null)"
  else
    LOG="$(cd "$REPO" && env "${vars[@]+"${vars[@]}"}" PATH="$SHIMS:$PATH" "$SCRIPT" "$@" 2>&1 <<<"$answer")"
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

log_is() {
  [[ "$(cat "$WORK/log")" == "$1" ]]
}

nothing_done() {
  ((STATUS != 0)) && [[ ! -s "$WORK/log" ]] && grep -qF -- "$1" <<<"$LOG"
}

# Both are new: each is published, then deprecated, in order.
: >"$WORK/registry"
run y -- a b
published_and_deprecated() {
  ((STATUS == 0)) && [[ "$(grep -o '^[a-z]* [^ ]*' "$WORK/log")" == $'publish --registry\ndeprecate @test/a@0.0.0\npublish --registry\ndeprecate b@0.0.0' ]] &&
    grep -qF 'https://www.npmjs.com/package/@test/a/access' <<<"$LOG"
}
check "new packages: each is published and deprecated" published_and_deprecated

placeholder_contents() {
  local line
  line="$(grep '^publish ' "$WORK/log" | head -n 1)"
  [[ "$line" == 'publish --registry https://registry.npmjs.org --@test:registry=https://registry.npmjs.org --access public --tag latest --provenance=false {"name":"@test/a","version":"0.0.0","description":"Placeholder. Does a.","license":"MIT","repository":{"type":"git","url":"https://github.com/o/r.git"}} [files=README.md package.json ]' ]]
}
check "placeholder: registry pinned, public, only name, version, description, license and repository; no scripts" placeholder_contents
check "placeholder without a description, license or repository" \
  grep -qF 'publish --registry https://registry.npmjs.org --access public --tag latest --provenance=false {"name":"b","version":"0.0.0","description":"Placeholder."}' "$WORK/log"

# Only 0.0.0 on npm (after a run that stopped partway): deprecated, not
# published again.
only_deprecated() {
  ((STATUS == 0)) && log_is $'deprecate @test/a@0.0.0\ndeprecate b@0.0.0'
}
run y -- a b
check "only 0.0.0 on npm: deprecated again, not published" only_deprecated

# A package with any other version on npm is refused before anything is done.
printf '%s\n' "@test/a@0.0.0" "@test/a@1.0.0" >"$WORK/registry"
run y -- b a
check "a package with a version other than 0.0.0 on npm: refused, nothing done" \
  nothing_done "@test/a has versions on npm other than 0.0.0"

: >"$WORK/registry"
run y -- a private
check "private package: refused, nothing done" nothing_done "@test/private"
run y -- a restricted
check "restricted package: refused, nothing done" nothing_done "@test/restricted"
run y -- tilde
check "name with ~: refused, nothing done" nothing_done "invalid package name"
run y -- a a
check "package given twice: refused, nothing done" nothing_done "@test/a is given twice"
run y -- missing
check "directory without package.json: refused" nothing_done "missing/package.json not found"

run n -- a
check "answer n: nothing done" nothing_done "Nothing published."
run none -- a
check "no stdin: fails with a message, nothing done" nothing_done "no answer"

# A failure doesn't stop the other packages; running again finishes the job.
: >"$WORK/registry"
run y SHIM_FAIL_DEPRECATE=@test/a -- a b
deprecate_failed() {
  ((STATUS != 0)) && [[ "$(grep -o '^[a-z]* [^ ]*' "$WORK/log")" == $'publish --registry\npublish --registry\ndeprecate b@0.0.0' ]] &&
    grep -qx '  @test/a' <<<"$LOG" && grep -qF 'Run the script again' <<<"$LOG"
}
check "deprecation fails for one package: the others go on, the failure is listed" deprecate_failed
run y -- a b
check "running again after a failed deprecation: only deprecates" only_deprecated

: >"$WORK/registry"
run y SHIM_FAIL_PUBLISH=@test/a -- a b
publish_failed() {
  ((STATUS != 0)) && [[ "$(grep -o '^[a-z]* [^ ]*' "$WORK/log")" == $'publish --registry\ndeprecate b@0.0.0' ]] &&
    grep -qF 'b@0.0.0' "$WORK/registry" && ! grep -qF '@test/a' "$WORK/registry" && grep -qx '  @test/a' <<<"$LOG"
}
check "publish fails for one package: the others go on, the failure is listed" publish_failed

rm -rf -- "$WORK"
if ((failures > 0)); then
  echo "$failures failure(s)"
  exit 1
fi
echo "All tests passed."
