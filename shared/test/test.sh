#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Tests for the shared scripts: require-tools.sh, detect-package-manager.sh
# and workspaces.sh.
# The pnpm tests need mikefarah yq v4 on PATH.
#
# Usage: shared/test/test.sh

set -euo pipefail

SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")/../scripts" && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/shared-test.XXXXXX")"
FAILURES="$WORK/failures"
: >"$FAILURES"

fail() {
  echo "not ok - $1"
  shift
  for line in "$@"; do echo "    $line"; done
  echo "x" >>"$FAILURES"
}

pass() {
  echo "ok - $1"
}

# expect <name> <expected> <actual>
expect() {
  if [[ "$3" == "$2" ]]; then
    pass "$1"
  else
    fail "$1" "expected: $(printf '%q' "$2")" "got:      $(printf '%q' "$3")"
  fi
}

# pkg <dir> [extra jq filter]: writes <dir>/package.json.
pkg() {
  local dir="$1" extra="${2:-.}"
  mkdir -p "$dir"
  jq -n --arg name "${dir##*/}" "{name: \$name, version: \"1.0.0\"} | $extra" >"$dir/package.json"
}

# workspaces <command> <package manager> <dir>: runs workspaces.sh, printing
# its output on one line, or "FAIL: <stderr>" if it fails.
workspaces() {
  local out
  if out="$("$SCRIPTS/workspaces.sh" "$@" 2>"$WORK/stderr")"; then
    tr '\n' ' ' <<<"$out" | sed 's/ $//'
  else
    printf 'FAIL: %s' "$(cat "$WORK/stderr")"
  fi
}

# expect_failure <name> <pattern> <command> <package manager> <dir>
expect_failure() {
  local test_name="$1" pattern="$2" actual
  shift 2
  actual="$(workspaces "$@")"
  if [[ "$actual" == "FAIL: "* ]] && grep -qF -- "$pattern" <<<"$actual"; then
    pass "$test_name"
  else
    fail "$test_name" "expected a failure containing: $pattern" "got: $actual"
  fi
}

# Patterns that both package managers reject: only exact paths and
# "<dir>/*", each optionally with a leading "!", are supported.
UNSUPPORTED_PATTERNS=(
  '**' 'packages/**' '**/x' 'packages/**/x' '*' '*/cli' 'packages/*/x' 'packages/a*' 'packages/*a'
  'packages/.*' '!**/test' '!!packages/a' 'packages/!a' '../other' 'packages/../x' 'packages/./a' '/abs'
  'packages//a' '/' '!/' '//a' 'packages/{a,b}' 'packages/?' 'packages/[ab]' 'packages/!(a)' 'packages/@(a)' 'packages\a'
)

# --- require-tools.sh --------------------------------------------------------

test_require_tools() {
  if (
    # shellcheck source=SCRIPTDIR/../scripts/require-tools.sh
    source "$SCRIPTS/require-tools.sh" test
    local ok=true version
    bash_version_supported 3 && ok=false
    bash_version_supported 4 && ok=false
    bash_version_supported 5 || ok=false
    bash_version_supported 6 || ok=false
    for version in jq-1.7 jq-1.7.1 jq-1.8.0 jq-1.10 jq-2.0; do
      jq_version_supported "$version" || ok=false
    done
    for version in jq-1.6 jq-1.5rc2 "jq version 1.7" "" gojq; do
      jq_version_supported "$version" && ok=false
    done
    [[ "$ok" == true ]]
  ); then
    pass "require-tools.sh: bash 5 and jq 1.7 or later"
  else
    fail "require-tools.sh: bash 5 and jq 1.7 or later"
  fi

  local dir="$WORK/old-jq"
  mkdir -p "$dir/bin"
  printf '#!/usr/bin/env bash\necho jq-1.6\n' >"$dir/bin/jq"
  chmod +x "$dir/bin/jq"
  expect "require-tools.sh: an older jq fails" \
    "FAIL: ::error::workspaces.sh needs jq 1.7 or later; jq on PATH is 'jq-1.6'. Use a runner image with jq 1.7 or later, such as ubuntu-24.04, or install it first." \
    "$(PATH="$dir/bin:$PATH" workspaces list yarn "$dir")"
  # Without jq on PATH: a directory with only bash and dirname in it.
  ln -s "$(command -v bash)" "$dir/bin/bash"
  ln -s "$(command -v dirname)" "$dir/bin/dirname"
  rm "$dir/bin/jq"
  expect "require-tools.sh: a missing jq fails" \
    "::error::workspaces.sh needs jq 1.7 or later, which is not installed." \
    "$(PATH="$dir/bin" "$dir/bin/bash" "$SCRIPTS/workspaces.sh" list yarn "$dir" 2>&1)"
}

# --- detect-package-manager.sh -----------------------------------------------

test_detect_package_manager() {
  local file="$WORK/package.json" json
  while IFS='|' read -r expected json; do
    printf '%s' "$json" >"$file"
    expect "detect-package-manager.sh: $json" "$expected" "$("$SCRIPTS/detect-package-manager.sh" "$file")"
  done <<'EOF'
yarn yarn.lock|{"packageManager":"yarn@4.19.0"}
pnpm pnpm-lock.yaml|{"packageManager":"pnpm@12.26.0"}
pnpm pnpm-lock.yaml|{"packageManager":"pnpm@12.26.0+sha512.abc"}
yarn yarn.lock|{"packageManager":"yarn@4.0.0-rc.42"}
yarn yarn.lock|{"packageManager":"yarn@4.0.0-rc.42+sha224.0a1b"}
pnpm pnpm-lock.yaml|{"packageManager":"pnpm@1.0.0-0.rc-1.0a"}
EOF

  # detect_fails <name> <expected stderr> [<argument>...]: the script must
  # fail, with nothing on stdout and the error on stderr.
  detect_fails() {
    local test_name="$1" pattern="$2" out
    shift 2
    if out="$("$SCRIPTS/detect-package-manager.sh" "$@" 2>"$WORK/stderr")"; then
      fail "detect-package-manager.sh: $test_name" "expected a failure, got: $out"
    elif [[ -z "$out" ]] && grep -qF -- "$pattern" "$WORK/stderr"; then
      pass "detect-package-manager.sh: $test_name"
    else
      fail "detect-package-manager.sh: $test_name" "stdout: $out" "stderr: $(cat "$WORK/stderr")"
    fi
  }

  # detect_fails_json <name> <expected stderr> <package.json contents>
  detect_fails_json() {
    printf '%s' "$3" >"$file"
    detect_fails "$1" "$2" "$file"
  }

  detect_fails "no argument" "::error::No package.json to read the package manager from."
  detect_fails "missing file" "::error::No package.json" /nonexistent
  detect_fails_json "empty file" "::error::No package.json" ""
  detect_fails_json "not JSON" "::error::package.json can't be read or is not a JSON object." "not json"
  detect_fails_json "not an object" "::error::package.json can't be read or is not a JSON object." "[]"
  detect_fails_json "only whitespace" "::error::package.json can't be read or is not a JSON object." $' \n'

  local missing="::error::The packageManager field in package.json is missing, empty or not a string. Set it to the package manager and version the project uses, such as \"packageManager\": \"pnpm@<version>\""
  detect_fails_json "field missing" "$missing" '{}'
  detect_fails_json "field empty" "$missing" '{"packageManager":""}'
  detect_fails_json "field null" "$missing" '{"packageManager":null}'
  detect_fails_json "field a number" "$missing" '{"packageManager":42}'
  detect_fails_json "field an object" "$missing" '{"packageManager":{"name":"pnpm"}}'

  for json in '"pnpm"' '"pnpm@"' '"pnpm@12"' '"pnpm@12.26"' '"pnpm@^12.26.0"' '"pnpm@latest"' \
    '"pnpm@12.26.0 "' '"pnpm@12.26.0\n"' '"pnpm@12.26.0+"' '"pnpm@https://example.com/pnpm.tgz"' \
    '"pnpm@012.26.0"' '"pnpm@12.026.0"' '"pnpm@12.26.0-"' '"pnpm@12.26.0-.."' '"pnpm@12.26.0-rc..1"' \
    '"pnpm@12.26.0\u0000"' '"pnpm@12.26.0\n\n"' '" pnpm@12.26.0"' '"\npnpm@12.26.0"' \
    '"pnpm@1.0.0-01"' '"pnpm@1.0.0-rc.01"' '"pnpm@1.0.0+.."' '"pnpm@1.0.0+a..b"' '"pnpm@1.0.0\\\\"'; do
    detect_fails_json "pnpm with an invalid version: $json" \
      "::error::The packageManager field in package.json must be pnpm@<version>, with an exact SemVer version (URL specs are not supported)" \
      "{\"packageManager\":$json}"
  done
  detect_fails_json "bare yarn" 'Set it to, for example, "packageManager": "yarn@<version>".' \
    '{"packageManager":"yarn"}'
  detect_fails_json "npm" "::error::Unsupported packageManager 'npm' in package.json. Supported: yarn, pnpm." \
    '{"packageManager":"npm@11.0.0"}'
  detect_fails_json "no name" "::error::Unsupported packageManager '' in package.json." \
    '{"packageManager":"@1.0.0"}'

  # The name comes from the repository: the error keeps only [A-Za-z0-9._-] of
  # it, so a newline in it can't start a workflow command.
  printf '%s' '{"packageManager":"x\n::add-mask::secret@1"}' >"$file"
  if "$SCRIPTS/detect-package-manager.sh" "$file" >/dev/null 2>"$WORK/stderr"; then
    fail "detect-package-manager.sh: an injected workflow command fails"
  else
    expect "detect-package-manager.sh: an injected workflow command is stripped" \
      "::error::Unsupported packageManager 'xadd-masksecret' in package.json. Supported: yarn, pnpm." \
      "$(cat "$WORK/stderr")"
  fi
}

# --- workspaces.sh: Yarn -----------------------------------------------------

# yarn_root <dir> <workspaces JSON>
yarn_root() {
  jq -n --argjson workspaces "$2" \
    '{name: "root", version: "1.0.0", private: true, packageManager: "yarn@4.19.0", workspaces: $workspaces}' \
    >"$1/package.json"
}

test_yarn() {
  local dir="$WORK/yarn"
  mkdir -p "$dir"
  (
    cd "$dir"
    yarn_root . '["packages/*", "tools/cli", "missing/*"]'
    pkg packages/b
    pkg packages/a
    mkdir -p packages/no-manifest packages/node_modules/x
    pkg packages/node_modules
    pkg packages/.hidden
    pkg tools/cli
    pkg packages/n '. + {private: true, workspaces: ["plugins/*"]}'
    pkg packages/n/plugins/p
  )
  expect "yarn: mode with workspaces" "monorepo" "$(workspaces mode yarn "$dir")"
  expect "yarn: order, nested workspaces, skipped directories" \
    ". packages/a packages/b packages/n packages/n/plugins/p tools/cli" "$(workspaces list yarn "$dir")"

  local workspaces_error="Could not read the workspaces field of package.json, which must be an array of non-empty strings"
  yarn_root "$dir" '{"packages": ["packages/*"]}'
  expect_failure "yarn: the object form fails (mode)" "$workspaces_error" mode yarn "$dir"
  expect_failure "yarn: the object form fails (list)" "The object form, {\"packages\": [...]}, is not supported" list yarn "$dir"
  for value in '"packages/*"' '[1]' '[null]' 'true'; do
    yarn_root "$dir" "$value"
    expect_failure "yarn: workspaces $value fails" "$workspaces_error" list yarn "$dir"
  done
  pkg "$dir/packages/n" '. + {private: true, workspaces: {packages: ["plugins/*"]}}'
  yarn_root "$dir" '["packages/*"]'
  expect_failure "yarn: the object form in a nested workspace fails" \
    "Could not read the workspaces field of packages/n/package.json, which must be an array" list yarn "$dir"
  pkg "$dir/packages/n" '. + {private: true, workspaces: ["plugins/*"]}'

  yarn_root "$dir" '[]'
  expect "yarn: an empty workspaces field is a monorepo" "monorepo" "$(workspaces mode yarn "$dir")"
  yarn_root "$dir" 'null'
  expect "yarn: a null workspaces field is a single package" "single ." \
    "$(workspaces mode yarn "$dir") $(workspaces list yarn "$dir")"

  # !<dir>/* excludes every directory directly in <dir>, even an exact path
  # whose name starts with ".".
  yarn_root "$dir" '["packages/*", "packages/.hidden", "!packages/*", "tools/cli"]'
  expect "yarn: !<dir>/* excludes names that start with '.'" ". tools/cli" "$(workspaces list yarn "$dir")"

  yarn_root "$dir" '["packages/*", "!packages/b", "tools/cli", "!tools/*", "!packages/n/plugins/p"]'
  expect "yarn: ! excludes, wherever it is, from its own file's matches" \
    ". packages/a packages/n packages/n/plugins/p" "$(workspaces list yarn "$dir")"

  pkg "$dir/packages/n" '. + {private: true, workspaces: ["plugins/*", "!plugins/p"]}'
  yarn_root "$dir" '["packages/*"]'
  expect "yarn: ! in a nested workspace" ". packages/a packages/b packages/n" "$(workspaces list yarn "$dir")"
  pkg "$dir/packages/n" '. + {private: true, workspaces: ["plugins/*"]}'

  for pattern in "${UNSUPPORTED_PATTERNS[@]}"; do
    yarn_root "$dir" "$(jq -n --arg pattern "$pattern" '[$pattern]')"
    expect_failure "yarn: rejects $pattern" "Unsupported workspace pattern '$pattern' in package.json" list yarn "$dir"
  done
  yarn_root "$dir" '["packages/*/x"]'
  expect_failure "yarn: mode rejects an unsupported pattern" "Unsupported workspace pattern 'packages/*/x'" mode yarn "$dir"
  pkg "$dir/packages/n" '. + {private: true, workspaces: ["plugins/**"]}'
  yarn_root "$dir" '["packages/*"]'
  expect_failure "yarn: rejects an unsupported pattern in a nested workspace" \
    "Unsupported workspace pattern 'plugins/**' in packages/n/package.json." list yarn "$dir"
  pkg "$dir/packages/n" '. + {private: true, workspaces: ["plugins/*"]}'
  yarn_root "$dir" '["a%b/**"]'
  expect_failure "yarn: the pattern in the error is escaped" "Unsupported workspace pattern 'a%25b/**'" list yarn "$dir"
  yarn_root "$dir" '[""]'
  expect_failure "yarn: an empty pattern fails" "$workspaces_error" list yarn "$dir"

  jq -n '{name: "root", version: "1.0.0", packageManager: "yarn@4.19.0"}' >"$dir/package.json"
  expect "yarn: no workspaces field is a single package" "single" "$(workspaces mode yarn "$dir")"
  expect "yarn: a single package lists the root" "." "$(workspaces list yarn "$dir")"

  # packageManager names Yarn, which ignores pnpm-workspace.yaml.
  printf 'packages:\n  - packages/*\n' >"$dir/pnpm-workspace.yaml"
  expect "yarn: a pnpm-workspace.yaml is ignored" "single" "$(workspaces mode yarn "$dir")"
  expect "yarn: a pnpm-workspace.yaml is ignored (list)" "." "$(workspaces list yarn "$dir")"
  rm "$dir/pnpm-workspace.yaml"
}

# --- workspaces.sh: pnpm -----------------------------------------------------

# pnpm_root <dir>: writes a root package.json that names pnpm.
pnpm_root() {
  jq -n '{name: "root", version: "1.0.0", private: true, packageManager: "pnpm@12.26.0"}' >"$1/package.json"
}

test_pnpm() {
  local dir="$WORK/pnpm"
  mkdir -p "$dir"
  (
    cd "$dir"
    pnpm_root .
    pkg packages/a
    pkg packages/b
    pkg packages/test
    pkg packages/grp/x
    pkg packages/grp/y
    pkg packages/nested/deep/z
    mkdir -p packages/no-manifest
    pkg packages/node_modules
    pkg packages/bower_components
    ln -s grp/x packages/link
    pkg packages/.hidden
    pkg tools/cli
    pkg tools/other
    pkg nested/x/test/y
  )

  # No pnpm-workspace.yaml.
  expect "pnpm: no pnpm-workspace.yaml is a single package" "single" "$(workspaces mode pnpm "$dir")"
  expect "pnpm: no pnpm-workspace.yaml lists the root" "." "$(workspaces list pnpm "$dir")"

  printf 'packages:\n  - "packages/*"\n  - "!packages/test"\n  - tools/cli\n  - "packages/grp/*"\n  - "!packages/grp/y"\n  - nested/x/test/y\n' >"$dir/pnpm-workspace.yaml"
  expect "pnpm: mode with packages" "monorepo" "$(workspaces mode pnpm "$dir")"
  expect "pnpm: * is one level, ! excludes, exact paths, skipped directories" \
    ". nested/x/test/y packages/a packages/b packages/grp/x tools/cli" \
    "$(workspaces list pnpm "$dir")"

  # A "!" pattern applies wherever it appears, before or after what it excludes.
  printf 'packages:\n  - "!packages/b"\n  - "!packages/test"\n  - "./packages/*"\n' >"$dir/pnpm-workspace.yaml"
  expect "pnpm: ! before the patterns it excludes" ". packages/a" "$(workspaces list pnpm "$dir")"

  printf 'packages:\n  - packages/a\n  - "!packages/*"\n' >"$dir/pnpm-workspace.yaml"
  expect "pnpm: !<dir>/* excludes an exact path" "monorepo ." "$(workspaces mode pnpm "$dir") $(workspaces list pnpm "$dir")"

  printf 'packages:\n  - packages/*/\n  - packages/*\n  - tools/cli/\n' >"$dir/pnpm-workspace.yaml"
  expect "pnpm: duplicates, trailing slash" \
    ". packages/a packages/b packages/test tools/cli" "$(workspaces list pnpm "$dir")"

  printf 'packages:\n  - packages/missing\n  - missing/*\n' >"$dir/pnpm-workspace.yaml"
  expect "pnpm: patterns that match nothing" "monorepo ." "$(workspaces mode pnpm "$dir") $(workspaces list pnpm "$dir")"

  # A file without packages, or with an empty list, is a single package.
  local content
  for content in 'packages: []' 'catalog:\n  react: ^19.0.0' '' 'packages:'; do
    printf '%b\n' "$content" >"$dir/pnpm-workspace.yaml"
    expect "pnpm: $(printf '%q' "$content") is a single package" "single ." \
      "$(workspaces mode pnpm "$dir") $(workspaces list pnpm "$dir")"
  done

  # Patterns that name only the root, or only exclude, are a single package.
  for content in 'packages:\n  - "."' 'packages:\n  - "./"\n  - "!foo"'; do
    printf '%b\n' "$content" >"$dir/pnpm-workspace.yaml"
    expect "pnpm: $(printf '%q' "$content") is a single package" "single ." \
      "$(workspaces mode pnpm "$dir") $(workspaces list pnpm "$dir")"
  done

  # A literal name that starts with "." works before any wildcard.
  pkg "$dir/.config/pkg"
  printf 'packages:\n  - .config/pkg\n' >"$dir/pnpm-workspace.yaml"
  expect "pnpm: a literal leading name that starts with '.'" ". .config/pkg" "$(workspaces list pnpm "$dir")"
  rm -r "$dir/.config"

  # Packages' own workspaces fields are ignored.
  printf 'packages:\n  - packages/a\n' >"$dir/pnpm-workspace.yaml"
  pkg "$dir/packages/a" '. + {workspaces: ["plugins/*"]}'
  pkg "$dir/packages/a/plugins/p"
  expect "pnpm: packages' workspaces fields are ignored" ". packages/a" "$(workspaces list pnpm "$dir")"

  local pattern
  for pattern in "${UNSUPPORTED_PATTERNS[@]}"; do
    printf 'packages:\n  - %s\n' "$(jq -n --arg pattern "$pattern" '$pattern')" >"$dir/pnpm-workspace.yaml"
    expect_failure "pnpm: rejects $pattern" "Unsupported workspace pattern '$pattern' in pnpm-workspace.yaml" list pnpm "$dir"
  done
  printf 'packages:\n  - "packages/**"\n' >"$dir/pnpm-workspace.yaml"
  expect_failure "pnpm: mode rejects an unsupported pattern" "Unsupported workspace pattern 'packages/**'" mode pnpm "$dir"

  printf 'packages: packages/*\n' >"$dir/pnpm-workspace.yaml"
  expect_failure "pnpm: packages that is not a list fails" "Could not read the packages" mode pnpm "$dir"
  printf 'packages:\n  - 1\n' >"$dir/pnpm-workspace.yaml"
  expect_failure "pnpm: a pattern that is not a string fails" "Could not read the packages" list pnpm "$dir"

  printf 'packages:\n  - packages/*\n' >"$dir/pnpm-workspace.yaml"
  jq '. + {workspaces: ["tools/*"]}' "$dir/package.json" >"$WORK/p" && mv "$WORK/p" "$dir/package.json"
  expect "pnpm: a workspaces field in package.json is ignored" ". packages/a packages/b packages/test" "$(workspaces list pnpm "$dir")"
  jq '. + {workspaces: {packages: ["tools/*", "**"]}}' "$dir/package.json" >"$WORK/p" && mv "$WORK/p" "$dir/package.json"
  expect "pnpm: a workspaces object in package.json is ignored" ". packages/a packages/b packages/test" "$(workspaces list pnpm "$dir")"
  pnpm_root "$dir"

  mkdir "$dir/pnpm-workspace.yml"
  expect_failure "pnpm: pnpm-workspace.yml fails" "not pnpm-workspace.yml" list pnpm "$dir"
  rmdir "$dir/pnpm-workspace.yml"

  pkg "$dir/packages/"$'bad\n::warning::x'
  expect_failure "pnpm: a workspace path with a control character fails" "contains a control character" list pnpm "$dir"
  rm -r "$dir/packages/"$'bad\n::warning::x'
}

test_pnpm_yq() {
  local dir="$WORK/pnpm-yq"
  mkdir -p "$dir/bin"
  pnpm_root "$dir"
  printf 'packages:\n  - packages/*\n' >"$dir/pnpm-workspace.yaml"
  printf '#!/usr/bin/env bash\necho "yq 3.4.3"\n' >"$dir/bin/yq"
  chmod +x "$dir/bin/yq"
  local actual
  actual="$(PATH="$dir/bin:$PATH" workspaces mode pnpm "$dir")"
  if [[ "$actual" == "FAIL: "*"not mikefarah yq v4"* ]]; then
    pass "pnpm: a yq other than mikefarah yq v4 fails"
  else
    fail "pnpm: a yq other than mikefarah yq v4 fails" "$actual"
  fi
}

test_usage() {
  local dir="$WORK/usage"
  mkdir -p "$dir"
  pnpm_root "$dir"
  expect_failure "an unsupported package manager fails" "Unsupported package manager 'npm'" list npm "$dir"
  expect_failure "a root without package.json fails" "No package.json" list pnpm "$WORK/nonexistent"
}

if ! yq --version 2>/dev/null | grep -q 'mikefarah/yq.* version v\?4\.'; then
  echo "These tests need mikefarah yq v4 on PATH." >&2
  exit 1
fi

test_require_tools
test_detect_package_manager
test_yarn
test_pnpm
test_pnpm_yq
test_usage

count="$(wc -l <"$FAILURES" | tr -d ' ')"
if ((count > 0)); then
  echo "$count failure(s)"
  exit 1
fi
echo "All tests passed."
