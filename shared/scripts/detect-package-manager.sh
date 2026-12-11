#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Prints the package manager and lockfile of a project, from the
# `packageManager` field of its package.json, on one line:
#
#   yarn yarn.lock
#   pnpm pnpm-lock.yaml
#
# The field is required, in the format Corepack requires:
# `<name>@<version>`, where <name> is yarn or pnpm and <version> is an exact
# SemVer version (X.Y.Z without leading zeros, optionally followed by
# -<prerelease> with non-empty dot-separated identifiers), optionally followed
# by +<hash>, such as `pnpm@12.26.0` or `yarn@4.19.0+sha512.<hex>`.
# check-changelog's scripts/workspaces.ts applies the same rule.
#
# Fails, with an ::error:: on stderr, if package.json is missing or empty,
# if the field is missing, empty or not a string, if it names another
# package manager, or if it has no exact version (a bare `pnpm`, `pnpm@12`,
# a range, a tag or a URL). Any part of the value in the error is first
# reduced to [A-Za-z0-9._-]: it comes from the repository, and a newline in it
# could inject a workflow command.
#
# Usage: detect-package-manager.sh <path/to/package.json>

set -euo pipefail

# Byte-wise character ranges in the checks below.
export LC_ALL=C

package_json="${1:-}"

error() {
  echo "::error::$1" >&2
  exit 1
}

if [[ -z "$package_json" || ! -s "$package_json" ]]; then
  error "No package.json to read the package manager from. Add a package.json with a packageManager field, such as \"packageManager\": \"pnpm@<version>\"."
fi

# jq prints, tab-separated: the field's state (missing, control or string) and
# its name (the part before the first @) reduced to [A-Za-z0-9._-]. So the
# value reaches bash only if it has no control characters: $(...) would drop a
# NUL and trailing newlines, and the check below would not see them.
info="$(jq -r '
  if type != "object" then "invalid"
  else .packageManager
    | if type != "string" or . == "" then "missing"
      else [
        (if explode | any(. < 32 or . == 127) then "control" else "string" end),
        (split("@")[0] | gsub("[^A-Za-z0-9._-]"; ""))
      ] | @tsv
      end
  end' "$package_json" 2>/dev/null)" || info="invalid"
IFS=$'\t' read -r state name <<<"$info"

case "$state" in
  invalid) error "package.json can't be read or is not a JSON object." ;;
  missing) error "The packageManager field in package.json is missing, empty or not a string. Set it to the package manager and version the project uses, such as \"packageManager\": \"pnpm@<version>\" or \"packageManager\": \"yarn@<version>\"." ;;
esac

# With whitespace or control characters around yarn, the value is malformed,
# not another package manager: the format check below reports it.
case "$name" in
  yarn) lockfile="yarn.lock" ;;
  pnpm) lockfile="pnpm-lock.yaml" ;;
  *) error "Unsupported packageManager '$name' in package.json. Supported: yarn, pnpm." ;;
esac

value=""
if [[ "$state" == "string" ]]; then
  value="$(jq -r '.packageManager' "$package_json")"
fi
# Bash matches ^ and $ at the start and end of the whole value, not of a line.
semver_number='(0|[1-9][0-9]*)'
prerelease='-[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*'
if [[ ! "$value" =~ ^(yarn|pnpm)@$semver_number\.$semver_number\.$semver_number($prerelease)?(\+[0-9A-Za-z.-]+)?$ ]]; then
  error "The packageManager field in package.json must be $name@<version>, with an exact version (X.Y.Z, optionally -<prerelease>) and optionally +<hash>, as Corepack requires. Set it to, for example, \"packageManager\": \"$name@<version>\"."
fi

echo "$name $lockfile"
