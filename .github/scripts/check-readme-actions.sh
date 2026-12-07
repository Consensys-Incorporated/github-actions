#!/usr/bin/env bash
#
# Usage: check-readme-actions.sh
#
# Fails unless the root README.md's "## Actions" section lists every action in
# the repository, and nothing else. An action is a directory with a tracked
# action.yml or action.yaml, outside .github. An entry is a bullet that starts
# with the action's directory as a code span link: - [`<directory>`](...
# Run it from anywhere in the repository.

set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

actions="$(
  git ls-files -- '*action.yml' '*action.yaml' ':!:.github/**' |
    sed -E 's#/action\.ya?ml$##' | LC_ALL=C sort -u
)"

# shellcheck disable=SC2016 # The backquotes in the sed program are literal.
listed="$(
  awk '/^## /{in_section = ($0 == "## Actions"); next} in_section' README.md |
    sed -nE 's/^- \[`([^`]+)`\]\(.*/\1/p' | LC_ALL=C sort
)"

if [[ -z "$listed" ]]; then
  echo "::error file=README.md::No action is listed under \"## Actions\"."
  exit 1
fi

status=0
while IFS= read -r action; do
  echo "::error file=README.md::Action $action is not listed under \"## Actions\"."
  status=1
done < <(LC_ALL=C comm -23 <(echo "$actions") <(uniq <<<"$listed"))

while IFS= read -r entry; do
  echo "::error file=README.md::\"## Actions\" lists $entry, which is not an action (no $entry/action.yml)."
  status=1
done < <(LC_ALL=C comm -13 <(echo "$actions") <(uniq <<<"$listed"))

duplicates="$(uniq -d <<<"$listed")"
if [[ -n "$duplicates" ]]; then
  while IFS= read -r entry; do
    echo "::error file=README.md::\"## Actions\" lists $entry more than once."
  done <<<"$duplicates"
  status=1
fi

if ((status == 0)); then
  echo "README.md lists all $(wc -l <<<"$actions" | tr -d ' ') actions."
fi
exit "$status"
