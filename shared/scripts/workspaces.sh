#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Finds the workspace packages of a project without running its package
# manager or anything else from the repository. Used by npm-publish-release,
# which tags the packages, and meant to be used by npm-publish, which
# publishes them, so that both agree on the package list.
#
# Usage:
#   workspaces.sh mode <package manager> [<root>]
#     Prints "monorepo" or "single".
#   workspaces.sh list <package manager> [<root>]
#     Prints the workspace directories, relative to <root>, one per line:
#     "." (the root) first, then the others. A single package prints ".".
#
# <package manager> is a name that detect-package-manager.sh prints (yarn or
# pnpm). <root> defaults to the current directory. Errors are printed to
# stderr as ::error:: workflow commands, and the script exits with status 1.
#
# Patterns, in Yarn's "workspaces" and in pnpm-workspace.yaml's "packages",
# are read the same way, relative to the file they are in. Only two forms are
# supported, each optionally with a leading "!":
#
#   - an exact path, such as "tools/cli", which matches that directory;
#   - a path whose last segment is "*", with exact segments before it, such as
#     "packages/*", which matches each directory directly in "packages" whose
#     name doesn't start with "." and isn't node_modules (or, for pnpm,
#     bower_components or a symbolic link).
#
# A leading "./" and trailing "/" are dropped, and a pattern that is then
# empty or "." names the root, which is always a workspace. A pattern with a
# leading "!" excludes the directories it matches, wherever it appears in the
# list; "!<dir>/*" excludes every directory directly in <dir>, including
# names that start with ".". Any other pattern fails, naming the pattern: "**", "*" in another
# segment or as part of a name, "?", braces, brackets, parentheses, "\",
# absolute paths, and empty, "." or ".." segments.
#
# Yarn reads the "workspaces" field of <root>/package.json, which must be an
# array of patterns (the object form, {"packages": [...]}, fails), and follows
# each workspace's own "workspaces" field. A project is a monorepo if the root
# package.json has a non-null "workspaces" field. A pnpm-workspace.yaml is ignored, as Yarn ignores it: the caller has
# read the package manager from the required "packageManager" field. The list
# is in the order `yarn workspaces list` uses: each workspace followed by its
# own nested workspaces, children sorted at each level.
#
# pnpm reads only the "packages" list of <root>/pnpm-workspace.yaml, with
# mikefarah yq v4. The root package.json's "workspaces" field is ignored, as
# pnpm ignores it. A project is a monorepo if that list has a pattern other
# than the root that doesn't start with "!"; a missing file, a file without
# "packages", or "packages: []" means a single package. Packages' own
# "workspaces" fields and nested pnpm-workspace.yaml files are ignored. After
# the root, the list is sorted. pnpm's other manifest formats, package.yaml
# and package.json5, are not read: a directory with only one of them is not a
# workspace.
#
# Either way, a workspace is a directory with a package.json. Patterns must
# be non-empty strings without control characters, and workspace paths must
# not contain control characters.
#
# Needs bash 5 or later and jq 1.7 or later (see require-tools.sh).

set -euo pipefail

# shellcheck source=SCRIPTDIR/require-tools.sh
source "$(dirname "${BASH_SOURCE[0]}")/require-tools.sh" workspaces.sh

# escape_data <value>: prints <value> with %, CR and LF percent-encoded, so
# repository text stays on one line in a workflow command.
escape_data() {
  local value="$1"
  value="${value//%/%25}"
  value="${value//$'\r'/%0D}"
  value="${value//$'\n'/%0A}"
  printf '%s' "$value"
}

error() {
  echo "::error::$1" >&2
}

# check_paths <path>...: fails if a workspace path contains a control
# character. Workspace paths are printed, and callers write them one per line
# and tab-separated, so they must not.
check_paths() {
  local path
  for path in "$@"; do
    if [[ "$path" =~ [[:cntrl:]] ]]; then
      error "Workspace path '$(escape_data "$path")' contains a control character."
      return 1
    fi
  done
}

# --- Patterns ----------------------------------------------------------------

# The jq filter that reads a list of patterns: prints each, one per line, or
# nothing for null. Fails unless the list is an array of non-empty strings
# without control characters, so that each pattern is one line.
readonly PATTERNS_JQ='
  if . == null then empty
  elif type != "array" then error("the patterns must be a list")
  else .[]
    | if type != "string" then error("patterns must be strings")
      elif . == "" then error("patterns must not be empty")
      elif test("[[:cntrl:]]") then error("patterns must not contain control characters")
      end
  end'

# parse_pattern <pattern> <source>
#
# Prints <pattern> as "!<path>" or "<path>": <path> without a leading "./" or
# trailing "/", "." for the root. Fails, naming the pattern and <source> (the
# file it is from, already escaped), unless <path> is an exact path or one
# whose last segment is "*" with exact segments before it.
parse_pattern() {
  local pattern="$1" source="$2" negated="" path i
  local -a segments
  local unsupported='[][*?{}()!\\]'
  path="$pattern"
  if [[ "$path" == '!'* ]]; then
    negated='!'
    path="${path#!}"
  fi
  while [[ "$path" == ./* ]]; do
    path="${path#./}"
  done
  if [[ "$path" == /* ]]; then
    error "Unsupported workspace pattern '$(escape_data "$pattern")' in $source: absolute paths are not supported."
    return 1
  fi
  while [[ "$path" == */ ]]; do
    path="${path%/}"
  done
  if [[ -z "$path" || "$path" == "." ]]; then
    printf '%s.\n' "$negated"
    return 0
  fi
  IFS=/ read -ra segments <<<"$path"
  for i in "${!segments[@]}"; do
    if ((i > 0 && i == ${#segments[@]} - 1)) && [[ "${segments[i]}" == "*" ]]; then
      continue
    fi
    if [[ -z "${segments[i]}" || "${segments[i]}" == "." || "${segments[i]}" == ".." || "${segments[i]}" =~ $unsupported ]]; then
      error "Unsupported workspace pattern '$(escape_data "$pattern")' in $source. Only exact paths and paths whose last segment is '*' (such as 'packages/*'), each optionally with a leading '!', are supported."
      return 1
    fi
  done
  printf '%s%s\n' "$negated" "$path"
}

# parse_patterns <source> <patterns>: prints each of <patterns> (one per
# line, from <source>, already escaped) parsed, one per line.
parse_patterns() {
  local source="$1" patterns="$2" pattern
  while IFS= read -r pattern; do
    [[ -n "$pattern" ]] || continue
    parse_pattern "$pattern" "$source" || return 1
  done <<<"$patterns"
}

# match_pattern <package manager> <root> <path>
#
# Prints, NUL-separated, the directories (relative to <root>) with a
# package.json that <path>, a parsed pattern without "!" and relative to
# <root>, matches.
match_pattern() {
  local package_manager="$1" root="$2" path="$3" child name
  if [[ "$path" != */\* ]]; then
    if [[ -f "$root/$path/package.json" ]]; then
      printf '%s\0' "$path"
    fi
    return 0
  fi
  # The glob skips names that start with ".".
  for child in "$root/${path%/\*}"/*/; do
    child="${child%/}"
    name="${child##*/}"
    [[ -d "$child" && "$name" != node_modules ]] || continue
    if [[ "$package_manager" == pnpm ]]; then
      [[ ! -L "$child" && "$name" != bower_components ]] || continue
    fi
    if [[ -f "$child/package.json" ]]; then
      printf '%s\0' "${child#"$root"/}"
    fi
  done
}

# excluded <dir> <path>...: succeeds if a parsed pattern <path> (without its
# "!" and relative to the root) matches the directory <dir>.
excluded() {
  local dir="$1" path
  shift
  for path in "$@"; do
    if [[ "$path" == */\* && "${dir%/*}" == "${path%/\*}" ]]; then
      return 0
    elif [[ "$dir" == "$path" ]]; then
      return 0
    fi
  done
  return 1
}

# workspace_children <package manager> <root> <dir> <parsed patterns>
#
# Prints the directories (relative to <root>) with a package.json that the
# parsed patterns (relative to <root>/<dir>) select, other than <dir>, sorted.
workspace_children() {
  local package_manager="$1" root="$2" dir="$3" parsed="$4" path child prefix=""
  local -a include=() exclude=() children=()
  [[ "$dir" == "." ]] || prefix="$dir/"
  while IFS= read -r path; do
    # <dir> itself is always a workspace and is never excluded.
    case "$path" in
      "" | . | !.) ;;
      !*) exclude+=("$prefix${path#!}") ;;
      *) include+=("$prefix$path") ;;
    esac
  done <<<"$parsed"

  for path in "${include[@]}"; do
    while IFS= read -r -d '' child; do
      excluded "$child" "${exclude[@]}" || children+=("$child")
    done < <(match_pattern "$package_manager" "$root" "$path")
  done

  if ((${#children[@]} > 0)); then
    check_paths "${children[@]}" || return 1
    printf '%s\n' "${children[@]}" | LC_ALL=C sort -u
  fi
}

# --- Yarn --------------------------------------------------------------------

# yarn_patterns <root> <dir>: prints the parsed patterns of the "workspaces"
# field of <root>/<dir>/package.json, one per line.
yarn_patterns() {
  local root="$1" dir="$2" source patterns
  source="package.json"
  [[ "$dir" == "." ]] || source="$(escape_data "$dir")/package.json"
  patterns="$(jq -r ".workspaces | $PATTERNS_JQ" "$root/$dir/package.json")" || {
    error "Could not read the workspaces field of $source, which must be an array of non-empty strings without control characters, such as [\"packages/*\"]. The object form, {\"packages\": [...]}, is not supported: move the patterns up to the workspaces field."
    return 1
  }
  parse_patterns "$source" "$patterns"
}

yarn_mode() {
  local root="$1"
  yarn_patterns "$root" "." >/dev/null || return 1
  if [[ "$(jq '.workspaces != null' "$root/package.json")" == "true" ]]; then
    echo monorepo
  else
    echo single
  fi
}

yarn_list() {
  local root="$1"
  declare -gA _visited_workspaces=([.]=1)
  _yarn_list_from "$root" "."
}

_yarn_list_from() {
  local root="$1" dir="$2" parsed children child
  local -a new_children=()
  echo "$dir"
  parsed="$(yarn_patterns "$root" "$dir")" || return 1
  children="$(workspace_children yarn "$root" "$dir" "$parsed")" || return 1
  while IFS= read -r child; do
    [[ -n "$child" ]] || continue
    if [[ -z "${_visited_workspaces[$child]:-}" ]]; then
      _visited_workspaces[$child]=1
      new_children+=("$child")
    fi
  done <<<"$children"
  for child in "${new_children[@]}"; do
    _yarn_list_from "$root" "$child" || return 1
  done
}

# --- pnpm --------------------------------------------------------------------

# require_yq: fails unless yq on PATH is mikefarah yq v4. The Python yq
# (kislyuk/yq) takes different arguments.
require_yq() {
  local version
  if ! command -v yq >/dev/null; then
    error "yq is not installed. pnpm workspaces are read from pnpm-workspace.yaml with mikefarah yq v4 (https://github.com/mikefarah/yq), which GitHub-hosted runners provide."
    return 1
  fi
  version="$(yq --version 2>&1 || true)"
  if [[ ! "$version" =~ mikefarah/yq.*\ version\ v?4\. ]]; then
    error "yq on PATH is '$(escape_data "$version")', not mikefarah yq v4 (https://github.com/mikefarah/yq), which is needed to read pnpm-workspace.yaml."
    return 1
  fi
}

# pnpm_patterns <root>: prints the parsed "packages" patterns of
# <root>/pnpm-workspace.yaml, one per line, or nothing if the file or the
# list is missing or empty.
pnpm_patterns() {
  local root="$1" file="$1/pnpm-workspace.yaml" json patterns
  if [[ -e "$root/pnpm-workspace.yml" ]]; then
    error "pnpm reads pnpm-workspace.yaml, not pnpm-workspace.yml. Rename the file."
    return 1
  fi
  if [[ ! -e "$file" && ! -L "$file" ]]; then
    return 0
  fi
  if [[ ! -f "$file" ]]; then
    error "pnpm-workspace.yaml is not a regular file."
    return 1
  fi
  require_yq || return 1
  # One JSON value per YAML document; none for an empty file.
  json="$(yq -o=json -I=0 '.packages' "$file")" || {
    error "Could not read pnpm-workspace.yaml."
    return 1
  }
  patterns="$(jq -rs "
    if length > 1 then error(\"more than one YAML document\") end
    | (if length == 0 then null else .[0] end)
    | $PATTERNS_JQ
  " <<<"$json")" || {
    error "Could not read the packages of pnpm-workspace.yaml."
    return 1
  }
  parse_patterns "pnpm-workspace.yaml" "$patterns"
}

# A monorepo if a pattern, other than "!" ones, names something other than
# the root.
pnpm_mode() {
  local root="$1" parsed path
  parsed="$(pnpm_patterns "$root")" || return 1
  while IFS= read -r path; do
    if [[ -n "$path" && "$path" != '!'* && "$path" != "." ]]; then
      echo monorepo
      return 0
    fi
  done <<<"$parsed"
  echo single
}

pnpm_list() {
  local root="$1" parsed
  parsed="$(pnpm_patterns "$root")" || return 1
  echo "."
  workspace_children pnpm "$root" "." "$parsed"
}

# --- Main --------------------------------------------------------------------

if (($# < 2 || $# > 3)); then
  echo "Usage: workspaces.sh mode|list <package manager> [<root>]" >&2
  exit 2
fi
command="$1"
package_manager="$2"
root="${3:-.}"
root="${root%/}"
[[ -n "$root" ]] || root="/"

case "$command" in
  mode | list) ;;
  *)
    echo "Usage: workspaces.sh mode|list <package manager> [<root>]" >&2
    exit 2
    ;;
esac

if [[ ! -f "$root/package.json" ]]; then
  error "No package.json in $(escape_data "$root")."
  exit 1
fi

case "$package_manager" in
  yarn)
    "yarn_$command" "$root"
    ;;
  pnpm)
    "pnpm_$command" "$root"
    ;;
  *)
    error "Unsupported package manager '$(escape_data "$package_manager")'. Supported: yarn, pnpm."
    exit 1
    ;;
esac
