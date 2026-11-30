#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Runs scripts/is-release.sh against fixture repositories. Each fixture has a
# local bare origin, and the script runs in a clone with --depth 2, as
# actions/checkout with fetch-depth: 2 leaves it (one fixture uses a full
# clone).
#
# Usage: test/fixtures.sh
#
# With --prepare-workspace <dir>, instead builds one fixture (a release commit
# whose version changed two commits back) cloned into <dir>, and prints
# "before=<sha>", for the action-level test.

set -euo pipefail

ACTION_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ACTION_DIR/scripts/is-release.sh"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/npm-is-release-test.XXXXXX")"
FAILURES="$WORK/failures"
: >"$FAILURES"

export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
# Command-scoped config from the caller's environment would show up in the
# token tests.
unset GIT_CONFIG_COUNT

# shellcheck disable=SC2016 # Literal backticks.
OCAP_PREFIXES='Release [version],Release v[version],Release/[version],Release/v[version],Release `[version]`'

# Builds a repository at $WORK/<name>.src with an origin at $WORK/<name>.git.
# Arguments after the name are commits, each "<version>|<subject>"; a version
# of "null" leaves the field out.
# Prints the SHA of each commit, one per line, oldest first. OBJECT_FORMAT
# (default sha1) sets the repositories' hash algorithm.
build() {
  local name="$1"
  shift
  local src="$WORK/$name.src" origin="$WORK/$name.git" i=0
  git init -q --bare --object-format="${OBJECT_FORMAT:-sha1}" "$origin"
  git init -q --object-format="${OBJECT_FORMAT:-sha1}" "$src"
  for spec in "$@"; do
    local version="${spec%%|*}" subject="${spec#*|}"
    i=$((i + 1))
    jq -n --arg version "$version" '{name: "root", version: $version, private: true}
      | if .version == "null" then del(.version) else . end' >"$src/package.json"
    echo "$i" >"$src/file.txt"
    git -C "$src" add -A
    git -C "$src" commit -q -m "$subject"
    git -C "$src" rev-parse HEAD
  done
  git -C "$src" push -q "$origin" HEAD:refs/heads/trunk
}

# Clones <name>'s origin with --depth 2 into $WORK/<name>.
clone() {
  local name="$1"
  git clone -q --depth 2 --branch trunk "file://$WORK/$name.git" "$WORK/$name"
}

# expect <true|false|error> <test name> <fixture> [VAR=value...]
expect() {
  local expected="$1" test_name="$2" name="$3"
  shift 3
  local output_file="$WORK/$name.out" log status actual
  : >"$output_file"
  set +e
  log="$(cd "$WORK/$name" && env GITHUB_OUTPUT="$output_file" COMMIT_STARTS_WITH= COMMIT_MESSAGE= GITHUB_TOKEN= GITHUB_SERVER_URL= \
    RUNNER_DEBUG= "$@" "$SCRIPT" 2>&1)"
  status=$?
  set -e
  printf '%s\n' "$log" >"$WORK/$name.log"
  if ((status != 0)); then
    actual=error
  else
    actual="$(sed -n 's/^IS_RELEASE=//p' "$output_file")"
  fi
  if [[ "$actual" == "$expected" ]]; then
    echo "ok - $test_name ($actual)"
  else
    echo "not ok - $test_name: expected $expected, got $actual"
    while IFS= read -r line; do echo "    $line"; done <<<"$log"
    echo "$test_name" >>"$FAILURES"
  fi
}

# Runs build, then reads the SHAs it printed into the shas array. Not
# `mapfile < <(build ...)`: set -e doesn't see a failure in a process
# substitution.
build_shas() {
  build "$@" >"$WORK/shas"
  mapfile -t shas <"$WORK/shas"
}

if [[ "${1:-}" == "--prepare-workspace" ]]; then
  dir="$2"
  build_shas workspace '1.1.0|Initial' '1.2.0|Bump version' '1.2.0|Release 1.2.0 (#5)'
  git clone -q --depth 2 --branch trunk "file://$WORK/workspace.git" "$dir"
  echo "before=${shas[0]}"
  exit 0
fi

# Kept with --prepare-workspace above: the clone's origin is in $WORK.
trap 'rm -rf -- "$WORK"' EXIT

build_shas unchanged '1.1.0|Initial' '1.1.0|Release 1.1.0 (#5)'
clone unchanged
expect false "version unchanged" unchanged BEFORE="${shas[0]}" COMMIT_STARTS_WITH="$OCAP_PREFIXES"

i=0
# shellcheck disable=SC2016 # Literal backticks.
for subject in 'Release 1.2.0 (#5)' 'Release v1.2.0 (#5)' 'Release/1.2.0' 'Release/v1.2.0' 'Release `1.2.0`'; do
  i=$((i + 1))
  build_shas "subject-$i" '1.1.0|Initial' "1.2.0|$subject"
  clone "subject-$i"
  expect true "subject: $subject" "subject-$i" BEFORE="${shas[0]}" COMMIT_STARTS_WITH="$OCAP_PREFIXES"
done

build_shas chore '1.1.0|Initial' '1.2.0|chore: bump'
clone chore
expect false "version changed, subject chore: bump" chore BEFORE="${shas[0]}" COMMIT_STARTS_WITH="$OCAP_PREFIXES"

# Upstream matched the prefix as a regex, so "." matched any character.
build_shas regex '1.1.0|Initial' '1.2.0|Release 1x2y0'
clone regex
expect false "version changed, subject Release 1x2y0 (literal match)" regex BEFORE="${shas[0]}" COMMIT_STARTS_WITH="$OCAP_PREFIXES"

build_shas regex-chars '1.1.0|Initial' '1.2.0|Release (1.2.0)'
clone regex-chars
expect true "prefix with regex metacharacters" regex-chars BEFORE="${shas[0]}" COMMIT_STARTS_WITH='Release ([version])'

build_shas spaced '1.1.0|Initial' '1.2.0|Release v1.2.0'
clone spaced
expect true "prefixes with spaces after the commas" spaced BEFORE="${shas[0]}" COMMIT_STARTS_WITH='Release [version], Release v[version]'
expect true "prefixes on separate lines" spaced BEFORE="${shas[0]}" COMMIT_STARTS_WITH=$'Release [version]\nRelease v[version]\n'
expect false "an empty prefix matches nothing" spaced BEFORE="${shas[0]}" COMMIT_STARTS_WITH='chore,, ,'

# Versions must be semver: they are printed, and a newline followed by "::"
# would start a workflow command.
build_shas prerelease '1.1.0|Initial' '1.2.0-rc.1+build.5|Release 1.2.0-rc.1+build.5'
clone prerelease
expect true "pre-release version with build metadata" prerelease BEFORE="${shas[0]}" COMMIT_STARTS_WITH="$OCAP_PREFIXES"

build_shas injected-after '1.1.0|Initial' $'1.2.0\n::warning::injected|Release 1.2.0'
clone injected-after
expect error "new version with a newline and a workflow command" injected-after BEFORE="${shas[0]}"
if grep -q '^::warning::injected' "$WORK/injected-after.log"; then
  echo "not ok - the injected workflow command is not printed"
  echo "injected workflow command printed" >>"$FAILURES"
else
  echo "ok - the injected workflow command is not printed"
fi

build_shas injected-before $'1.1.0\n::warning::injected|Initial' '1.2.0|Release 1.2.0'
clone injected-before
expect error "previous version with a newline" injected-before BEFORE="${shas[0]}"

build_shas not-semver '1.1.0|Initial' '1.2|Release 1.2'
clone not-semver
expect error "new version that is not semver" not-semver BEFORE="${shas[0]}"

build_shas no-version 'null|Initial' '1.2.0|Release 1.2.0'
clone no-version
expect error "previous package.json without a version" no-version BEFORE="${shas[0]}"

# With skip-checkout the caller's working tree may differ from HEAD; the
# committed version counts.
build_shas uncommitted '1.1.0|Initial' '1.1.0|Release 1.2.0'
clone uncommitted
jq '.version = "1.2.0"' "$WORK/uncommitted/package.json" >"$WORK/uncommitted.json"
mv "$WORK/uncommitted.json" "$WORK/uncommitted/package.json"
expect false "uncommitted version change in the working tree" uncommitted BEFORE="${shas[0]}" COMMIT_STARTS_WITH="$OCAP_PREFIXES"

build_shas no-prefix '1.1.0|Initial' '1.2.0|chore: bump'
clone no-prefix
expect true "version changed, no commit-starts-with" no-prefix BEFORE="${shas[0]}"

build_shas message '1.1.0|Initial' '1.2.0|chore: bump'
clone message
expect true "commit-message overrides the HEAD subject" message BEFORE="${shas[0]}" COMMIT_STARTS_WITH="$OCAP_PREFIXES" COMMIT_MESSAGE='Release 1.2.0'
expect false "commit-message that does not match" message BEFORE="${shas[0]}" COMMIT_STARTS_WITH="$OCAP_PREFIXES" COMMIT_MESSAGE='chore: bump'

# Version changed in the first of two pushed commits; HEAD^ has the new version.
# BEFORE is outside the depth-2 clone, so the script must fetch it.
build_shas multi '1.1.0|Initial' '1.2.0|Bump version' '1.2.0|Release 1.2.0 (#5)'
clone multi
expect true "multi-commit push compares with BEFORE, not HEAD^" multi BEFORE="${shas[0]}" COMMIT_STARTS_WITH="$OCAP_PREFIXES"
expect false "single-commit comparison with HEAD^" multi BEFORE="${shas[1]}" COMMIT_STARTS_WITH="$OCAP_PREFIXES"

# With a token, the fetch gets it as an Authorization header through
# GIT_CONFIG_* (a file:// origin ignores the header, so a git shim records the
# config entries it was given).
mkdir -p "$WORK/shims"
cat >"$WORK/shims/git" <<EOF
#!/usr/bin/env bash
if [[ "\$1" == fetch ]]; then
  {
    echo "count=\${GIT_CONFIG_COUNT:-}"
    for ((i = 0; i < \${GIT_CONFIG_COUNT:-0}; i++)); do
      key="GIT_CONFIG_KEY_\$i" value="GIT_CONFIG_VALUE_\$i"
      echo "\$i: \${!key}=\${!value}"
    done
  } >>"$WORK/git-fetch.log"
fi
exec "$(command -v git)" "\$@"
EOF
chmod +x "$WORK/shims/git"
TOKEN_HEADER="AUTHORIZATION: basic $(printf 'x-access-token:secret' | base64 | tr -d '\n')"
TOKEN_KEY="http.https://github.example/.extraheader"

# check_fetch_log <name> <expected log>
check_fetch_log() {
  if [[ "$(cat "$WORK/git-fetch.log")" == "$2" ]]; then
    echo "ok - $1"
  else
    echo "not ok - $1: got"
    sed 's/^/    /' "$WORK/git-fetch.log"
    echo "$1" >>"$FAILURES"
  fi
}

build_shas token '1.1.0|Initial' '1.2.0|Bump version' '1.2.0|Release 1.2.0 (#5)'
clone token
: >"$WORK/git-fetch.log"
expect true "multi-commit push with a token" token BEFORE="${shas[0]}" COMMIT_STARTS_WITH="$OCAP_PREFIXES" \
  GITHUB_TOKEN=secret GITHUB_SERVER_URL=https://github.example PATH="$WORK/shims:$PATH"
check_fetch_log "the token is passed to the fetch, after a reset of the same key" \
  "count=2
0: $TOKEN_KEY=
1: $TOKEN_KEY=$TOKEN_HEADER"

build_shas token2 '1.1.0|Initial' '1.2.0|Bump version' '1.2.0|Release 1.2.0 (#5)'
clone token2
: >"$WORK/git-fetch.log"
expect true "multi-commit push with a token and existing GIT_CONFIG_* entries" token2 BEFORE="${shas[0]}" \
  GITHUB_TOKEN=secret GITHUB_SERVER_URL=https://github.example PATH="$WORK/shims:$PATH" \
  GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.example GIT_CONFIG_VALUE_0=kept
check_fetch_log "existing GIT_CONFIG_* entries are kept" \
  "count=3
0: core.example=kept
1: $TOKEN_KEY=
2: $TOKEN_KEY=$TOKEN_HEADER"

# Under RUNNER_DEBUG the script traces commands, but not the credential.
build_shas token3 '1.1.0|Initial' '1.2.0|Bump version' '1.2.0|Release 1.2.0 (#5)'
clone token3
trace="$(cd "$WORK/token3" && env GITHUB_OUTPUT="$WORK/token3.out" COMMIT_STARTS_WITH= COMMIT_MESSAGE= \
  RUNNER_DEBUG=1 GITHUB_TOKEN=secret BEFORE="${shas[0]}" "$SCRIPT" 2>&1)"
encoded="$(printf 'x-access-token:secret' | base64 | tr -d '\n')"
if grep -q '^+ ' <<<"$trace" && ! grep '^+' <<<"$trace" | grep -qE "secret|$encoded"; then
  echo "ok - the debug trace leaves out the token"
else
  echo "not ok - the debug trace leaves out the token:"
  while IFS= read -r line; do echo "    $line"; done <<<"$trace"
  echo "debug trace" >>"$FAILURES"
fi

# check <name> <command...>: the command succeeds.
check() {
  local check_name="$1"
  shift
  if "$@"; then
    echo "ok - $check_name"
  else
    echo "not ok - $check_name"
    echo "$check_name" >>"$FAILURES"
  fi
}

not() {
  ! "$@"
}

# has_commit <fixture> <sha>
has_commit() {
  git -C "$WORK/$1" cat-file -e "$2^{commit}" 2>/dev/null
}

# is_shallow <fixture>
is_shallow() {
  [[ "$(git -C "$WORK/$1" rev-parse --is-shallow-repository)" == true ]]
}

# A single-commit push: BEFORE is HEAD^, already in the depth-2 clone, so the
# script doesn't fetch and doesn't use the token. The origin is unreachable,
# so a fetch would fail.
build_shas present '1.1.0|Initial' '1.2.0|Release 1.2.0 (#5)'
clone present
git -C "$WORK/present" remote set-url origin "file://$WORK/missing.git"
: >"$WORK/git-fetch.log"
expect true "BEFORE already present, unreachable origin" present BEFORE="${shas[0]}" COMMIT_STARTS_WITH="$OCAP_PREFIXES" \
  GITHUB_TOKEN=secret GITHUB_SERVER_URL=https://github.example PATH="$WORK/shims:$PATH"
check_fetch_log "BEFORE already present: no fetch, so the token is not used" ""
check "BEFORE already present: no warning" not grep -q '^::warning::' "$WORK/present.log"

# BEFORE is outside the depth-2 clone: the script fetches only that commit,
# and the clone stays shallow.
build_shas shallow '1.0.0|Initial' '1.1.0|Before' '1.2.0|Bump version' '1.2.0|Release 1.2.0 (#5)'
clone shallow
expect true "BEFORE missing from a shallow clone" shallow BEFORE="${shas[1]}" COMMIT_STARTS_WITH="$OCAP_PREFIXES"
check "shallow clone: BEFORE is fetched" has_commit shallow "${shas[1]}"
check "shallow clone: BEFORE's parent is not fetched" not has_commit shallow "${shas[0]}"
check "shallow clone: the clone stays shallow" is_shallow shallow

# BEFORE is missing from a full clone (here, on a branch the clone doesn't
# have, as after a force-push): the fetch has no --depth, so the clone isn't
# made shallow.
build_shas full '1.1.0|Initial' '1.2.0|Release 1.2.0 (#5)'
git -C "$WORK/full.src" checkout -q -b side "${shas[0]}"
echo side >"$WORK/full.src/file.txt"
git -C "$WORK/full.src" commit -q -am 'Side'
side="$(git -C "$WORK/full.src" rev-parse HEAD)"
git -C "$WORK/full.src" push -q "$WORK/full.git" side
git clone -q --single-branch --branch trunk "file://$WORK/full.git" "$WORK/full"
check "full clone: BEFORE is missing before the run" not has_commit full "$side"
expect true "BEFORE missing from a full clone" full BEFORE="$side" COMMIT_STARTS_WITH="$OCAP_PREFIXES"
check "full clone: BEFORE is fetched" has_commit full "$side"
check "full clone: the clone is not made shallow" not is_shallow full

# BEFORE is missing and the fetch fails.
build_shas unreachable '1.1.0|Initial' '1.2.0|Bump version' '1.2.0|Release 1.2.0 (#5)'
clone unreachable
git -C "$WORK/unreachable" remote set-url origin "file://$WORK/missing.git"
expect error "BEFORE missing and the fetch fails" unreachable BEFORE="${shas[0]}"

expect error "empty BEFORE" multi BEFORE=
# A push that creates a branch has an all-zero before SHA. Documented limitation.
expect error "all-zero BEFORE (new branch)" multi BEFORE=0000000000000000000000000000000000000000

# BEFORE must be a full SHA. A value starting with "-" would otherwise reach
# git fetch as an option: --upload-pack runs a command on a local origin.
expect error "BEFORE that is a git option" multi BEFORE="--upload-pack=touch $WORK/pwned;git-upload-pack"
if [[ -e "$WORK/pwned" ]]; then
  echo "not ok - BEFORE that is a git option does not run a command"
  echo "BEFORE option ran a command" >>"$FAILURES"
else
  echo "ok - BEFORE that is a git option does not run a command"
fi
build_shas before-format '1.1.0|Initial' '1.2.0|Release 1.2.0 (#5)'
clone before-format
expect error "abbreviated BEFORE" before-format BEFORE="${shas[0]:0:12}"
expect error "BEFORE that is a ref" before-format BEFORE=HEAD^
expect true "upper-case BEFORE" before-format BEFORE="$(tr a-f A-F <<<"${shas[0]}")"

OBJECT_FORMAT=sha256 build_shas sha256 '1.1.0|Initial' '1.2.0|Bump version' '1.2.0|Release 1.2.0 (#5)'
clone sha256
expect true "SHA-256 repository (64-character BEFORE)" sha256 BEFORE="${shas[0]}"

count="$(wc -l <"$FAILURES" | tr -d ' ')"
if ((count > 0)); then
  echo "$count failure(s):"
  cat "$FAILURES"
  exit 1
fi
echo "All fixture tests passed."
