#!/usr/bin/env bash
#
# Usage: check-readme-actions.sh
#
# Tests ../check-readme-actions.sh: runs it in scratch git repositories, each
# with its own README.md and actions, and checks its exit status and output.

set -euo pipefail

# Keep the user's git configuration, such as a global excludes file, out of the
# scratch repositories.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

script="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/check-readme-actions.sh"

scratch="$(mktemp -d "${TMPDIR:-/tmp}/check-readme-actions.XXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT

failures=0
cases=0

# Usage: make_repo <name> <action file>... <<<"<README.md>"
# Creates a git repository under $scratch with the given README.md (from
# stdin) and tracked action files, and prints its path.
make_repo() {
  local repo="$scratch/$1"
  shift
  mkdir "$repo"
  git -C "$repo" init -q
  cat >"$repo/README.md"
  local file
  for file in "$@"; do
    mkdir -p "$repo/$(dirname "$file")"
    echo 'name: test' >"$repo/$file"
  done
  git -C "$repo" add -A
  # The check must run in the scratch repository, never in this one.
  if [[ "$(git -C "$repo" rev-parse --show-toplevel)" != "$(cd "$repo" && pwd -P)" ]]; then
    echo "$repo is not the top level of its own repository." >&2
    exit 1
  fi
  echo "$repo"
}

# Usage: expect <description> <repo> <pass|fail> [<expected output line>...]
# Runs the check in <repo> and compares its exit status with the expectation.
# Each expected line must appear verbatim in the output, and the output must
# have no other error annotations.
expect() {
  local description="$1" repo="$2" expected="$3"
  shift 3
  cases=$((cases + 1))
  local output actual=pass
  output="$(cd "$repo" && "$script" 2>&1)" || actual=fail
  local problems=()
  if [[ "$actual" != "$expected" ]]; then
    problems+=("expected the check to $expected, but it did $actual")
  fi
  local line expected_errors=0 errors
  for line in "$@"; do
    [[ "$line" != ::error* ]] || expected_errors=$((expected_errors + 1))
    if ! grep -qxF -- "$line" <<<"$output"; then
      problems+=("missing output line: $line")
    fi
  done
  errors="$(grep -c '^::error' <<<"$output" || true)"
  if ((errors != expected_errors)); then
    problems+=("expected $expected_errors error annotations, got $errors")
  fi
  if ((${#problems[@]} == 0)); then
    echo "ok - $description"
  else
    failures=$((failures + 1))
    echo "not ok - $description"
    printf '  %s\n' "${problems[@]}"
    printf '  output:\n'
    while IFS= read -r line; do
      printf '    %s\n' "$line"
    done <<<"$output"
  fi
}

# Good links, nested actions and action.yaml.
repo="$(make_repo good a/action.yml b/action.yml c/action.yaml nested/d/action.yml .github/e/action.yml <<'EOF'
# Repo

## Actions

Some text.

- [`a`](a): the first action.
- [`b`](b/action.yml): the second action,
  continued.
- [`c`](c/action.yaml): the third action.
- [`nested/d`](nested/d): a nested action.

## Other

- not an entry, but outside the section
EOF
)"
expect "good links, nested and action.yaml actions" "$repo" pass \
  "README.md lists every action (4)."

repo="$(make_repo bad-link a/action.yml b/action.yml c/action.yml d/action.yml e/action.yaml f/action.yml <<'EOF'
## Actions

- [`a`](nowhere): bad.
- [`b`](a): another action's directory.
- [`c`](c/README.md): a file that isn't the action.
- [`d`](): empty.
- [`e`](e/action.yml): the action has action.yaml.
- [`f`](f/action.yaml): the action has action.yml.
EOF
)"
expect "a bad link" "$repo" fail \
  "::error file=README.md,line=3::a links to nowhere; link it to a, a/action.yml or a/action.yaml." \
  "::error file=README.md,line=4::b links to a; link it to b, b/action.yml or b/action.yaml." \
  "::error file=README.md,line=5::c links to c/README.md; link it to c, c/action.yml or c/action.yaml." \
  "::error file=README.md,line=6::d links to ; link it to d, d/action.yml or d/action.yaml." \
  "::error file=README.md,line=7::e links to e/action.yml, which isn't a tracked file." \
  "::error file=README.md,line=8::f links to f/action.yaml, which isn't a tracked file."

repo="$(make_repo not-entry a/action.yml <<'EOF'
## Actions

- [`a`](a): fine.
- a bullet that isn't an entry
* [`a`](a): another bullet marker.
EOF
)"
expect "a bullet that isn't an entry" "$repo" fail \
  "::error file=README.md,line=4::Not an entry; write it as - [\`<directory>\`](<link>): - a bullet that isn't an entry" \
  "::error file=README.md,line=5::Not an entry; write it as - [\`<directory>\`](<link>): * [\`a\`](a): another bullet marker."

repo="$(make_repo duplicate a/action.yml <<'EOF'
## Actions

- [`a`](a): once.
- [`a`](a/action.yml): twice.
EOF
)"
expect "a duplicate" "$repo" fail \
  "::error file=README.md,line=4::a is already listed, on line 3."

repo="$(make_repo unknown a/action.yml .github/b/action.yml <<'EOF'
## Actions

- [`a`](a): an action.
- [`b`](b): not an action.
- [`.github/b`](.github/b): under .github.
EOF
)"
expect "an unknown entry" "$repo" fail \
  "::error file=README.md,line=4::b is not an action: it has no action.yml or action.yaml." \
  "::error file=README.md,line=5::.github/b is not an action: it has no action.yml or action.yaml."

repo="$(make_repo missing a/action.yml b/action.yaml <<'EOF'
## Actions

- [`a`](a): an action.

## Actions elsewhere

- [`b`](b): in another section.
EOF
)"
expect "a missing action" "$repo" fail \
  "::error file=README.md::Action b is not listed under \"## Actions\"."

repo="$(make_repo no-section a/action.yml <<'EOF'
# Repo

### Actions

- [`a`](a): under a level 3 heading.
EOF
)"
expect "a missing section" "$repo" fail \
  "::error file=README.md::README.md has no \"## Actions\" section."

repo="$(make_repo crlf a/action.yml b/action.yml <<'EOF'
## Actions

- [`a`](a): an action.
- [`b`](b/action.yml)
EOF
)"
awk '{ printf "%s\r\n", $0 }' "$repo/README.md" >"$repo/README.md.crlf"
mv "$repo/README.md.crlf" "$repo/README.md"
expect "CRLF line endings" "$repo" pass \
  "README.md lists every action (2)."

echo "$((cases - failures)) of $cases cases passed."
((failures == 0))
