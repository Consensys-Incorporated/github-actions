#!/usr/bin/env bash
#
# Usage: check-readme-actions.sh
#
# Fails unless the root README.md's "## Actions" section lists every action in
# the repository, and nothing else, each once. An action is a directory with a
# tracked action.yml or action.yaml, outside .github. Every bullet in the
# section must be an entry of the form: - [`<directory>`](<link>)..., where
# <link> is <directory>, or <directory>/action.yml or <directory>/action.yaml
# if that file is tracked.
# Errors are printed as GitHub annotations. Run it from anywhere in the
# repository.

set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

readme=README.md
section='## Actions'

action_files="$(
  git -c core.quotePath=false ls-files -- \
    ':(glob)**/action.yml' ':(glob)**/action.yaml' ':!:.github/**'
)"
actions="$(sed -nE 's#^(.+)/action\.ya?ml$#\1#p' <<<"$action_files" | LC_ALL=C sort -u)"

# One line per bullet in the section, with fields separated by US (\037):
# <line number>, <entry name, or empty if the bullet isn't an entry>, <link>,
# <bullet>. A tab wouldn't do: `read` merges adjacent tabs, losing an empty
# field. A heading of level 1 or 2 ends the section.
# shellcheck disable=SC2016 # The backquotes in the awk program are literal.
bullets="$(
  awk -v section="$section" '
    { sub(/\r$/, "") }
    /^##? / { in_section = ($0 == section); if (in_section) found = 1; next }
    in_section && /^[[:space:]]*[-*+][[:space:]]/ {
      name = ""
      link = ""
      if (match($0, /^- \[`[^`]+`\]\([^)]*\)/)) {
        entry = substr($0, 1, RLENGTH)
        name_end = index(entry, "`](")
        name = substr(entry, 5, name_end - 5)
        link = substr(entry, name_end + 3, RLENGTH - name_end - 3)
      }
      printf "%d\037%s\037%s\037%s\n", NR, name, link, $0
    }
    END { if (!found) exit 3 }
  ' "$readme"
)" || {
  echo "::error file=$readme::$readme has no \"$section\" section."
  exit 1
}

status=0
error() {
  echo "::error file=$readme,line=$1::$2"
  status=1
}

declare -A listed=()
while IFS=$'\037' read -r line name link bullet; do
  [[ -n "$line" ]] || continue
  if [[ -z "$name" ]]; then
    error "$line" "Not an entry; write it as - [\`<directory>\`](<link>): $bullet"
    continue
  fi
  if [[ "$link" == "$name/action.yml" || "$link" == "$name/action.yaml" ]]; then
    if ! grep -qxF -- "$link" <<<"$action_files"; then
      error "$line" "$name links to $link, which isn't a tracked file."
    fi
  elif [[ "$link" != "$name" ]]; then
    error "$line" "$name links to $link; link it to $name, $name/action.yml or $name/action.yaml."
  fi
  if [[ -n "${listed[$name]:-}" ]]; then
    error "$line" "$name is already listed, on line ${listed[$name]}."
  else
    listed[$name]=$line
    if ! grep -qxF -- "$name" <<<"$actions"; then
      error "$line" "$name is not an action: it has no action.yml or action.yaml."
    fi
  fi
done <<<"$bullets"

count=0
while IFS= read -r action; do
  [[ -n "$action" ]] || continue
  count=$((count + 1))
  if [[ -z "${listed[$action]:-}" ]]; then
    echo "::error file=$readme::Action $action is not listed under \"$section\"."
    status=1
  fi
done <<<"$actions"

if ((status == 0)); then
  echo "$readme lists every action ($count)."
fi
exit "$status"
