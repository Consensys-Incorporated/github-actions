#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Tests publish.sh's mode selection, main.sh's checks, install-pkdiff.sh's
# `npm ci` and report.sh's pkdiff arguments with `yarn`, `npm` and `pkdiff`
# replaced by shims that record their arguments; and that pkdiff's lockfile
# downloads only from the npm registry.
#
# Usage: test/publish-modes.sh

set -euo pipefail

ACTION_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPTS="$ACTION_DIR/scripts"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/npm-publish-test.XXXXXX")"
SHIMS="$WORK/shims"
failures=0

mkdir -p "$SHIMS"

# npm: `npm view [options] -- <name>@<version> version` and
# `npm view [options] -- <name> versions` print a version, or an array of one,
# iff <spec> is a line of $WORK/published (`versions` prints only the
# registry's ["0.0.0-stage"] stub for a "<name> stub" line) (found next to the shim: npm view
# runs with an empty environment), fail with E500 if the file has a "!error"
# line, print nothing and exit 0 (as older npm versions do for no match) if it
# has a "!empty" line, and fail with E404 otherwise. A bare name looked up with `version` fails:
# that is only the version `latest` points to, not whether any version exists.
# Fails, too, if <spec> doesn't follow `--`, or if the options
# don't include `--registry https://registry.npmjs.org` and, for a scoped
# <spec>, `--@<scope>:registry=https://registry.npmjs.org`: npm_config_*
# variables from the caller's job could otherwise redirect the lookup. Fails,
# too, if a proxy or npm_config_* variable (in any case) reaches it, if
# `--userconfig` and `--globalconfig` aren't empty files, or if it doesn't run
# in a directory with its own package.json and no .npmrc (npm would otherwise
# load an .npmrc from a parent directory): a proxy could answer for the
# registry.
cat >"$SHIMS/npm" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" == "view" ]]; then
  published="$(dirname "$0")/../published"
  if [[ ! -f package.json || -e .npmrc || "$PWD" == /tmp ]]; then
    echo "npm shim: npm view run in $PWD, which has no package.json of its own" >&2
    exit 1
  fi
  if env | grep -qiE '^(https?_proxy|all_proxy|npm_config_)'; then
    echo "npm shim: proxy or npm_config_* variable in npm view's environment" >&2
    exit 1
  fi
  options=()
  while (($# > 0)) && [[ "$1" != "--" ]]; do
    options+=("$1")
    shift
  done
  for config in --userconfig --globalconfig; do
    file=""
    for ((i = 0; i < ${#options[@]} - 1; i++)); do
      if [[ "${options[i]}" == "$config" ]]; then
        file="${options[i + 1]}"
      fi
    done
    if [[ -z "$file" || ! -f "$file" || -s "$file" ]]; then
      echo "npm shim: $config is not an empty file" >&2
      exit 1
    fi
  done
  if (($# < 2)); then
    echo "npm shim: no -- before the spec" >&2
    exit 1
  fi
  if [[ " ${options[*]} " != *" --registry https://registry.npmjs.org "* ]]; then
    echo "npm shim: no --registry https://registry.npmjs.org" >&2
    exit 1
  fi
  if [[ "$2" == @*/* && " ${options[*]} " != *" --${2%%/*}:registry=https://registry.npmjs.org "* ]]; then
    echo "npm shim: no --${2%%/*}:registry=https://registry.npmjs.org" >&2
    exit 1
  fi
  if [[ "$2" == ?*@* && "$3" != "version" || "$2" != ?*@* && "$3" != "versions" ]]; then
    echo "npm shim: npm view $2 $3" >&2
    exit 1
  fi
  if grep -qxF -- "$2" "$published"; then
    if [[ "$3" == "versions" ]]; then echo '["1.0.0"]'; else echo '"1.0.0"'; fi
    exit 0
  fi
  if grep -qxF -- "$2 stub" "$published"; then
    echo '["0.0.0-stage"]'
    exit 0
  fi
  if grep -qxF -- '!empty' "$published"; then
    exit 0
  fi
  if grep -qxF -- '!error' "$published"; then
    echo '{"error": {"code": "E500", "summary": "Internal Server Error"}}'
    echo "npm error code E500" >&2
    exit 1
  fi
  echo '{"error": {"code": "E404", "summary": "Not Found"}}'
  echo "npm error code E404" >&2
  exit 1
fi
# npm ci: logs its arguments and the files in its directory, and installs a
# pkdiff that logs its arguments, and pkdiff's diff2html unless
# $SHIM_NO_DIFF2HTML is set.
if [[ "$1" == "ci" ]]; then
  printf 'npm' >>"$SHIM_LOG"
  printf ' %q' "$@" >>"$SHIM_LOG"
  printf ' [files=%s]\n' "$(LC_ALL=C ls -A | tr '\n' ' ')" >>"$SHIM_LOG"
  mkdir -p node_modules/.bin
  if [[ -z "${SHIM_NO_DIFF2HTML:-}" ]]; then
    mkdir -p node_modules/pkdiff/node_modules/diff2html
  fi
  cat >node_modules/.bin/pkdiff <<'PKDIFF'
#!/usr/bin/env bash
printf 'pkdiff' >>"$SHIM_LOG"
printf ' %q' "$@" >>"$SHIM_LOG"
# npm pack runs under TMPDIR: it must be the working directory, with a
# package.json of its own and no .npmrc.
if [[ -n "${TMPDIR:-}" && "$PWD" == "$TMPDIR" && -f package.json && ! -e .npmrc ]]; then
  echo ' [private-dir]' >>"$SHIM_LOG"
else
  echo " [shared-dir: PWD=$PWD TMPDIR=${TMPDIR:-}]" >>"$SHIM_LOG"
fi
PKDIFF
  chmod +x node_modules/.bin/pkdiff
  exit 0
fi
echo "npm shim: unexpected command $*" >&2
exit 1
EOF

# yarn: logs its arguments and whether YARN_NPM_AUTH_TOKEN is set; implements
# --version, `workspaces list` (prints $SHIM_WORKSPACES) and `pack --out`.
# Prints a workflow command, as a packed file's name could. Packs and
# publishes only through the corepack shim: plain `yarn` in a workspace runs
# the Yarn that the workspace names. Fails, without logging, in the package
# named $SHIM_FAIL_PACKAGE.
cat >"$SHIMS/yarn" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" == "--version" ]]; then
  echo "${SHIM_YARN_VERSION:-4.18.1}"
  exit 0
fi
if [[ "$1 $2" == "workspaces list" ]]; then
  printf '%s\n' "$SHIM_WORKSPACES"
  exit 0
fi
if [[ -z "${SHIM_VIA_COREPACK:-}" ]]; then
  echo "yarn shim: $1 run without corepack yarn@<version>" >&2
  exit 1
fi
if [[ -n "${SHIM_FAIL_PACKAGE:-}" && "$(jq -r .name package.json)" == "$SHIM_FAIL_PACKAGE" ]]; then
  echo "yarn shim: failing in $SHIM_FAIL_PACKAGE" >&2
  exit 1
fi
printf 'yarn' >>"$SHIM_LOG"
printf ' %q' "$@" >>"$SHIM_LOG"
printf ' [token=%s]\n' "${YARN_NPM_AUTH_TOKEN:+set}" >>"$SHIM_LOG"
echo "::warning::from yarn"
if [[ "$1" == "pack" && "$2" == "--out" ]]; then
  name="$(jq -r .name package.json)"
  version="$(jq -r .version package.json)"
  out="${3//%s/${name//\//-}}"
  out="${out//%v/$version}"
  echo "tarball of $name@$version" >"$out"
fi
EOF

# corepack: `corepack yarn@<version> <args>` runs the yarn shim with <args>,
# but only if <version> is the root's ($SHIM_YARN_VERSION, as `yarn
# --version` prints it).
cat >"$SHIMS/corepack" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" != "yarn@${SHIM_YARN_VERSION:-4.18.1}" ]]; then
  echo "corepack shim: expected yarn@${SHIM_YARN_VERSION:-4.18.1}, got $1" >&2
  exit 1
fi
shift
SHIM_VIA_COREPACK=1 exec "$(dirname "$0")/yarn" "$@"
EOF
chmod +x "$SHIMS/npm" "$SHIMS/yarn" "$SHIMS/corepack"

PKG="$WORK/pkg"
mkdir -p "$PKG"
echo '{"name": "@test/npm-publish-modes", "version": "1.2.3"}' >"$PKG/package.json"
PACK_DIR="$WORK/packages"
mkdir -p "$PACK_DIR"
TARBALL="$PACK_DIR/@test-npm-publish-modes-1.2.3.tgz"

# run_publish [VAR=value...]: runs publish.sh in $PKG, by default as a dry
# run. publish.sh looks nothing up on npm: main.sh does.
run_publish() {
  : >"$WORK/published"
  : >"$WORK/shim.log"
  : >"$WORK/output"
  : >"$WORK/summary"
  rm -f "$TARBALL"
  set +e
  LOG="$(cd "$PKG" && env -u ACTIONS_ID_TOKEN_REQUEST_URL -u YARN_NPM_AUTH_TOKEN \
    PATH="$SHIMS:$PATH" SHIM_LOG="$WORK/shim.log" \
    PACK_DIR="$PACK_DIR" GITHUB_STEP_SUMMARY="$WORK/summary" \
    PUBLISH_NPM_TAG=next DRY_RUN=true REPOSITORY_VISIBILITY=public ROOT_YARN_VERSION=4.18.1 "$@" "$SCRIPTS/publish.sh" 2>&1)"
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
    echo "    shim log: $(cat "$WORK/shim.log")"
    failures=$((failures + 1))
  fi
}

# shellcheck disable=SC2016 # Literal backticks in the summary.
packed() {
  ((STATUS == 0)) && grep -qxF "yarn pack --out $PACK_DIR/%s-%v.tgz [token=]" "$WORK/shim.log" &&
    ! grep -q 'npm publish' "$WORK/shim.log" && test -f "$TARBALL" &&
    grep -qx '### @test/npm-publish-modes' "$WORK/summary" && grep -q '^- Checksum: `[0-9a-f]\{40\}`$' "$WORK/summary" &&
    grep -q '^- Integrity: `sha512-' "$WORK/summary"
}

published_with() {
  ((STATUS == 0)) && [[ "$(cat "$WORK/shim.log")" == "$1" ]] && test ! -e "$TARBALL"
}

failed_with() {
  ((STATUS != 0)) && grep -qF -- "$1" <<<"$LOG" && [[ ! -s "$WORK/shim.log" ]]
}

run_publish
check "dry-run true packs" packed

run_publish ACTIONS_ID_TOKEN_REQUEST_URL=https://oidc
check "dry-run true with OIDC packs" packed

run_publish DRY_RUN=false ACTIONS_ID_TOKEN_REQUEST_URL=https://oidc
check "dry-run false with OIDC: staged publish with provenance" \
  published_with 'yarn npm publish --tag next --staged --provenance [token=]'

run_publish DRY_RUN=false ACTIONS_ID_TOKEN_REQUEST_URL=https://oidc REPOSITORY_VISIBILITY=private
check "dry-run false with OIDC in a private repository: no provenance" \
  published_with 'yarn npm publish --tag next --staged [token=]'

# A token interferes with OIDC publishing; environment.sh unsets it.
run_publish DRY_RUN=false ACTIONS_ID_TOKEN_REQUEST_URL=https://oidc YARN_NPM_AUTH_TOKEN=token
check "a YARN_NPM_AUTH_TOKEN from the caller's job is unset before publishing" \
  published_with 'yarn npm publish --tag next --staged --provenance [token=]'

run_publish DRY_RUN=false
check "dry-run false without OIDC: fails" failed_with "OIDC is not available"

for value in "" True yes 1; do
  run_publish ACTIONS_ID_TOKEN_REQUEST_URL=https://oidc DRY_RUN="$value"
  check "dry-run '$value' fails without publishing" failed_with "'dry-run' must be 'true' or 'false'"
done

# Yarn's output is wrapped in ::stop-commands::<token> ... ::<token>::.
yarn_output_quoted() {
  local token
  token="$(sed -n 's/^::stop-commands::\([0-9a-f]\{32\}\)$/\1/p' <<<"$LOG")"
  [[ -n "$token" ]] &&
    [[ "$(grep -A 1 -xF "::stop-commands::$token" <<<"$LOG")" == "::stop-commands::$token"$'\n'"::warning::from yarn" ]] &&
    grep -qxF "::$token::" <<<"$LOG"
}
run_publish
check "yarn pack's output is not read as workflow commands" yarn_output_quoted
run_publish DRY_RUN=false ACTIONS_ID_TOKEN_REQUEST_URL=https://oidc
check "yarn npm publish's output is not read as workflow commands" yarn_output_quoted

run_publish DRY_RUN=false ACTIONS_ID_TOKEN_REQUEST_URL=https://oidc PUBLISH_NPM_TAG='beta tag'
check "npm-tag is passed as one argument" \
  published_with 'yarn npm publish --tag beta\ tag --staged --provenance [token=]'

# Yarn runs as the root's version through Corepack, never as the `yarn` that
# the workspace's package.json would select.
run_publish DRY_RUN=false ACTIONS_ID_TOKEN_REQUEST_URL=https://oidc ROOT_YARN_VERSION=4.17.0 SHIM_YARN_VERSION=4.17.0
check "the root's Yarn version publishes, through corepack yarn@<version>" \
  published_with 'yarn npm publish --tag next --staged --provenance [token=]'
run_publish ROOT_YARN_VERSION=
check "without ROOT_YARN_VERSION: fails without publishing" failed_with "ROOT_YARN_VERSION must be set"

echo '{"name": "@test/npm-publish-modes", "version": "0.0.0"}' >"$PKG/package.json"
run_publish DRY_RUN=false ACTIONS_ID_TOKEN_REQUEST_URL=https://oidc
check "version 0.0.0 is skipped" bash -c "(($STATUS == 0)) && [[ ! -s '$WORK/shim.log' ]]"
echo '{"name": "@test/npm-publish-modes", "version": "1.2.3"}' >"$PKG/package.json"

# main.sh checks, in a polyrepo. The package is on npm, at another version,
# unless a test says otherwise.
run_main() {
  : >"$WORK/shim.log"
  : >"$WORK/output"
  set +e
  LOG="$(cd "${MAIN_DIR:-$PKG}" && env -u ACTIONS_ID_TOKEN_REQUEST_URL -u YARN_NPM_AUTH_TOKEN \
    PATH="$SHIMS:$PATH" SHIM_LOG="$WORK/shim.log" PACK_DIR="$PACK_DIR" \
    GITHUB_OUTPUT="$WORK/output" GITHUB_STEP_SUMMARY="$WORK/summary" \
    PUBLISH_NPM_TAG=next DRY_RUN=true YARN_RC_FILENAME=.yarnrc-test.yml "$@" "$SCRIPTS/main.sh" 2>&1)"
  STATUS=$?
  set -e
}
echo "@test/npm-publish-modes" >"$WORK/published"

run_main YARN_RC_FILENAME=
check "missing Yarn configuration file fails" failed_with "YARN_RC_FILENAME not set"

run_main PUBLISH_NPM_TAG=
check "empty npm-tag fails" failed_with "'npm-tag' not set"

for value in "" yes; do
  run_main DRY_RUN="$value"
  check "main.sh: dry-run '$value' fails" failed_with "'dry-run' must be 'true' or 'false'"
done

run_main SHIM_YARN_VERSION=4.15.0
check "Yarn older than 4.16 fails" failed_with "Yarn 4.16.0 or higher is required"

run_main SHIM_YARN_VERSION=3.8.7
check "Yarn 3 fails" failed_with "Yarn 4.16.0 or higher is required"

run_main SHIM_YARN_VERSION=4.16.0
check "Yarn 4.16.0 is accepted, and packs as yarn@4.16.0; packing sets dry-run=true" \
  bash -c "(($STATUS == 0)) && grep -q 'yarn pack' '$WORK/shim.log' && grep -qx 'dry-run=true' '$WORK/output'"

run_main SHIM_YARN_VERSION='4.18.1 --help'
check "a Yarn version that isn't MAJOR.MINOR.PATCH fails" failed_with "Unexpected Yarn version"

run_main DRY_RUN=false ACTIONS_ID_TOKEN_REQUEST_URL=https://oidc REPOSITORY_VISIBILITY=public
check "polyrepo with OIDC: published" \
  published_with 'yarn npm publish --tag next --staged --provenance [token=]'

run_main DRY_RUN=false
check "polyrepo, dry-run false without OIDC: fails before publishing" \
  failed_with "OIDC is not available. Grant the job 'id-token: write'."

# A package with no version on npm fails the action, dry run or not, and
# before the OIDC check: the job has no OIDC here.
: >"$WORK/published"
for dry_run in true false; do
  run_main DRY_RUN="$dry_run"
  check "polyrepo never published, dry-run $dry_run, no OIDC: fails as never published" \
    failed_with "::error::@test/npm-publish-modes has never been published to npm"
done

printf '%s\n' "@test/npm-publish-modes" "@test/npm-publish-modes@1.2.3" >"$WORK/published"
run_main
check "polyrepo whose version is already on npm: nothing published, dry-run=false" \
  bash -c "(($STATUS == 0)) && grep -q 'No packages need publishing' <<<\"\$1\" && [[ ! -s '$WORK/shim.log' ]] && grep -qx 'dry-run=false' '$WORK/output'" _ "$LOG"
# A proxy could answer for the registry; npm view runs without the caller's
# proxy and npm_config_* variables.
proxies=(HTTPS_PROXY=http://proxy.invalid https_proxy=http://proxy.invalid
  npm_config_https_proxy=http://proxy.invalid NPM_CONFIG_PROXY=http://proxy.invalid)
run_main "${proxies[@]}"
check "polyrepo whose version is already on npm, with proxy variables set: nothing published" \
  bash -c "(($STATUS == 0)) && grep -q 'No packages need publishing' <<<\"\$1\" && [[ ! -s '$WORK/shim.log' ]]" _ "$LOG"
echo "@test/npm-publish-modes" >"$WORK/published"
run_main "${proxies[@]}"
check "polyrepo on npm at another version, with proxy variables set: packed" \
  bash -c "(($STATUS == 0)) && grep -q 'yarn pack' '$WORK/shim.log'"

echo '{"name": "@test/npm-publish-modes", "version": "1.2.3", "private": true}' >"$PKG/package.json"
run_main
check "private polyrepo root: not published" \
  bash -c "(($STATUS == 0)) && grep -q 'The package is private' <<<\"\$1\" && [[ ! -s '$WORK/shim.log' ]]" _ "$LOG"
echo '{"name": "@test/npm-publish-modes", "version": "1.2.3"}' >"$PKG/package.json"

echo '!error' >"$WORK/published"
run_main
check "polyrepo with an npm lookup error: fails" failed_with "failed with exit code 1"
check "an npm lookup error: npm's error output is printed" failed_with "npm error code E500"

# Older npm versions answer a spec with no match with exit 0 and no output.
printf '%s\n' "@test/npm-publish-modes" '!empty' >"$WORK/published"
run_main
check "npm view with no output for the version: packed" \
  bash -c "(($STATUS == 0)) && grep -q 'yarn pack' '$WORK/shim.log'"
echo "@test/npm-publish-modes stub" >"$WORK/published"
run_main DRY_RUN=true
check "only the registry's 0.0.0-stage stub on npm: never published" \
  failed_with "@test/npm-publish-modes has never been published"
echo '!empty' >"$WORK/published"
run_main
check "npm view with no output for the package: never published" \
  failed_with "@test/npm-publish-modes has never been published"
echo "@test/npm-publish-modes" >"$WORK/published"

# Names and versions from the repository are validated before they are
# printed or used.
no_injected_command() {
  ! grep -q '^::warning::injected' <<<"$LOG"
}
jq -n '{name: "@test/npm-publish-modes", version: "1.2.3\n::warning::injected"}' >"$PKG/package.json"
run_main
check "invalid version: fails" failed_with "Invalid version for package @test/npm-publish-modes"
check "invalid version: not printed as a workflow command" no_injected_command
echo '{"name": "@test/npm-publish-modes", "version": "v1.2.3"}' >"$PKG/package.json"
run_main
check "version with a v prefix: fails" failed_with "Invalid version for package @test/npm-publish-modes: v1.2.3"
jq -n '{name: "@test/x\n::warning::injected", version: "1.2.3"}' >"$PKG/package.json"
run_main
check "invalid name: fails" failed_with "Invalid package name"
check "invalid name: not printed as a workflow command" no_injected_command
echo '{"name": "@test/npm-publish-modes", "version": "1.2.3-beta.1+build.5"}' >"$PKG/package.json"
run_main
check "prerelease version with build metadata is accepted" \
  bash -c "(($STATUS == 0)) && grep -q 'yarn pack' '$WORK/shim.log'"
echo '{"name": "@test/npm-publish-modes", "version": "1.2.3"}' >"$PKG/package.json"

# main.sh in a monorepo, whose public workspaces Yarn lists as c, a and b. All
# three are on npm; b is on npm at its version.
MONO="$WORK/mono"
for name in a b c; do
  mkdir -p "$MONO/packages/$name"
  echo "{\"name\": \"@test/$name\", \"version\": \"1.0.0\"}" >"$MONO/packages/$name/package.json"
done
echo '{"name": "root", "private": true, "workspaces": ["packages/*"]}' >"$MONO/package.json"
mono_workspaces='{"location":"packages/c","name":"@test/c"}
{"location":"packages/a","name":"@test/a"}
{"location":"packages/b","name":"@test/b"}'
mono_published=$'@test/a\n@test/b\n@test/b@1.0.0\n@test/c'
echo "$mono_published" >"$WORK/published"

packed_c_then_a() {
  ((STATUS == 0)) && [[ "$(grep -c '^yarn pack' "$WORK/shim.log")" == 2 ]] &&
    [[ "$(grep -o 'from packages/[a-c]' <<<"$LOG")" == $'from packages/c\nfrom packages/a' ]] &&
    test -f "$PACK_DIR/@test-a-1.0.0.tgz" && test -f "$PACK_DIR/@test-c-1.0.0.tgz" &&
    test ! -e "$PACK_DIR/@test-b-1.0.0.tgz" && grep -qx 'dry-run=true' "$WORK/output"
}

stopped_after_c() {
  ((STATUS != 0)) && [[ "$(grep -o 'from packages/[a-c]' <<<"$LOG")" == 'from packages/c' ]] &&
    [[ ! -s "$WORK/shim.log" ]]
}

rm -f "$PACK_DIR"/*.tgz
MAIN_DIR="$MONO" run_main SHIM_WORKSPACES="$mono_workspaces"
check "monorepo: pending workspaces are packed in the order Yarn lists them" packed_c_then_a

rm -f "$PACK_DIR"/*.tgz
MAIN_DIR="$MONO" run_main SHIM_WORKSPACES="$mono_workspaces" SHIM_FAIL_PACKAGE=@test/c
check "monorepo: the first failure stops the remaining workspaces" stopped_after_c

MAIN_DIR="$MONO" run_main SHIM_WORKSPACES="$mono_workspaces" DRY_RUN=false
check "monorepo, dry-run false without OIDC: fails before publishing any workspace" \
  bash -c "(($STATUS != 0)) && grep -qF 'OIDC is not available. Grant' <<<\"\$1\" && ! grep -q 'from packages/' <<<\"\$1\" && [[ ! -s '$WORK/shim.log' ]]" _ "$LOG"

# a and c have never been published: nothing is packed or published, and both
# are listed, in order.
printf '%s\n' "@test/b" "@test/b@1.0.0" >"$WORK/published"
never_published_a_and_c() {
  ((STATUS != 0)) && [[ ! -s "$WORK/shim.log" ]] && ! grep -q 'from packages/' <<<"$LOG" &&
    [[ "$(grep -o '^::error::@test/[a-c] has never been published' <<<"$LOG")" == \
      $'::error::@test/a has never been published\n::error::@test/c has never been published' ]] &&
    grep -q '^::error::Nothing was published or packed' <<<"$LOG"
}
# No OIDC: the never-published check comes first.
for dry_run in true false; do
  rm -f "$PACK_DIR"/*.tgz
  MAIN_DIR="$MONO" run_main SHIM_WORKSPACES="$mono_workspaces" DRY_RUN="$dry_run"
  check "monorepo with never-published packages, dry-run $dry_run, no OIDC: lists them, publishes and packs nothing" \
    never_published_a_and_c
done
echo "$mono_published" >"$WORK/published"

# A name with a space and a quote reaches needs-publish.sh whole, which
# rejects it.
echo '{"name": "@test/it'"'"'s a", "version": "1.0.0"}' >"$MONO/packages/a/package.json"
MAIN_DIR="$MONO" run_main SHIM_WORKSPACES="$mono_workspaces"
check "monorepo: a name with a space and a quote is rejected whole" failed_with "Invalid package name: @test/it\\'s\\ a"
echo '{"name": "@test/a", "version": "1.0.0"}' >"$MONO/packages/a/package.json"
: >"$WORK/published"

rm -f "$TARBALL" "$PACK_DIR"/*.tgz

# install-pkdiff.sh installs from the lockfile, without install scripts, from
# the npm registry, into a new directory: a file left there doesn't survive.
PKDIFF_DIR="$WORK/pkdiff"
run_install() {
  : >"$WORK/shim.log"
  set +e
  LOG="$(env PATH="$SHIMS:$PATH" SHIM_LOG="$WORK/shim.log" ACTION_PATH="$ACTION_DIR" PKDIFF_DIR="$PKDIFF_DIR" \
    "$@" "$SCRIPTS/install-pkdiff.sh" 2>&1)"
  STATUS=$?
  set -e
}

# Without diff2html under node_modules/pkdiff, as after an install with
# another layout or one that did nothing, install-pkdiff.sh fails.
run_install SHIM_NO_DIFF2HTML=1
check "install-pkdiff.sh fails if diff2html isn't nested under pkdiff" \
  bash -c "(($STATUS != 0)) && grep -q \"^::error::npm ci did not install pkdiff's diff2html\" <<<\"\$1\"" _ "$LOG"

mkdir -p "$PKDIFF_DIR"
echo "registry=https://example.invalid/" >"$PKDIFF_DIR/.npmrc"
run_install
pkdiff_installed() {
  ((STATUS == 0)) &&
    [[ "$(cat "$WORK/shim.log")" == 'npm ci --ignore-scripts --no-audit --no-fund --install-strategy=shallow --registry https://registry.npmjs.org [files=package-lock.json package.json ]' ]] &&
    test -x "$PKDIFF_DIR/node_modules/.bin/pkdiff"
}
check "install-pkdiff.sh runs npm ci with --ignore-scripts, --install-strategy=shallow and --registry in a new directory" pkdiff_installed

# pkdiff's lockfile pins every package to a registry.npmjs.org tarball. It
# nests pkdiff's dependencies under node_modules/pkdiff, as a global install
# does (npm install --install-strategy=shallow): pkdiff reads diff2html's files
# from its own node_modules, and install-pkdiff.sh runs `npm ci` with
# --install-strategy=shallow, which keeps the lockfile's layout.
# On failure, the log lists the packages that aren't pinned to the registry.
LOG="$(jq --raw-output '
  .packages | to_entries[] | select(.key != "") |
  select((.value.resolved // "" | startswith("https://registry.npmjs.org/") | not) or
    (.value.integrity // "" | startswith("sha512-") | not)) |
  "not pinned: \(.key)"
' "$ACTION_DIR/pkdiff/package-lock.json")"
lockfile_pinned() {
  jq --exit-status '
    .lockfileVersion == 3 and
    .packages["node_modules/pkdiff/node_modules/diff2html"] != null and
    ([.packages | to_entries[] | select(.key != "") | .value] as $deps |
      ($deps | length) > 0 and
      all($deps[]; (.resolved // "" | startswith("https://registry.npmjs.org/")) and (.integrity // "" | startswith("sha512-"))))
  ' "$ACTION_DIR/pkdiff/package-lock.json" >/dev/null
}
check "pkdiff's lockfile is version 3, nests diff2html and resolves every package to https://registry.npmjs.org/" lockfile_pinned

# pkdiff's minimist is overridden from 0.2.1 to 0.2.4, which fixes a
# prototype-pollution advisory (GHSA-xvch-5gv4-984h).
LOG="$(jq --compact-output '.packages | with_entries(select(.key | endswith("/minimist")))' "$ACTION_DIR/pkdiff/package-lock.json")"
minimist_overridden() {
  jq --exit-status '.packages["node_modules/pkdiff/node_modules/minimist"].version == "0.2.4"' \
    "$ACTION_DIR/pkdiff/package-lock.json" >/dev/null
}
check "pkdiff's lockfile overrides pkdiff's minimist to 0.2.4" minimist_overridden

# report.sh runs the installed pkdiff, not one on PATH, and pins its download
# of <name>@latest to the npm registry.
cat >"$SHIMS/pkdiff" <<'EOF'
#!/usr/bin/env bash
echo "pkdiff from PATH" >>"$SHIM_LOG"
EOF
chmod +x "$SHIMS/pkdiff"
mkdir -p "$WORK/report/package"
echo '{"name": "@test/npm-publish-modes", "version": "1.2.3"}' >"$WORK/report/package/package.json"
tar -czf "$TARBALL" -C "$WORK/report" package
run_report() {
  : >"$WORK/shim.log"
  set +e
  LOG="$(PATH="$SHIMS:$PATH" SHIM_LOG="$WORK/shim.log" PACK_DIR="$PACK_DIR" PKDIFF_DIR="$1" \
    "$SCRIPTS/report.sh" 2>&1)"
  STATUS=$?
  set -e
}

# Without an installed pkdiff, report.sh fails rather than ignoring it.
mkdir -p "$WORK/no-pkdiff"
run_report "$WORK/no-pkdiff"
check "report.sh fails if pkdiff isn't installed" \
  bash -c "(($STATUS != 0)) && grep -q '^::error::.*/node_modules/.bin/pkdiff is not executable' <<<\"\$1\" && [[ ! -s '$WORK/shim.log' ]]" _ "$LOG"

run_report "$PKDIFF_DIR"
pkdiff_pinned() {
  ((STATUS == 0)) && [[ "$(wc -l <"$WORK/shim.log")" -eq 1 ]] &&
    grep -q '^pkdiff .* --registry https://registry\.npmjs\.org .*-- .* \[private-dir\]$' "$WORK/shim.log"
}
check "report.sh runs the installed pkdiff with --registry https://registry.npmjs.org, in a private TMPDIR" pkdiff_pinned

rm -f "$TARBALL" "$PACK_DIR"/*.tgz
if ((failures > 0)); then
  echo "$failures failure(s)"
  exit 1
fi
echo "All tests passed."
