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
# Yarn reads the "workspaces" field of <root>/package.json (an array, or an
# object with "packages"), and follows each workspace's own "workspaces"
# field. A project is a monorepo if the root package.json has a "workspaces"
# field. A pnpm-workspace.yaml fails: the project is probably a pnpm project
# whose package.json doesn't name pnpm in "packageManager". Patterns may be "<dir>/*" or literal paths. The list is in the order
# `yarn workspaces list` uses: each workspace followed by its own nested
# workspaces, children sorted at each level.
#
# pnpm reads only the "packages" list of <root>/pnpm-workspace.yaml, with
# mikefarah yq v4, and fails if the root package.json has a "workspaces"
# field. A project is a monorepo if that list has a pattern other than "."
# that doesn't start with "!"; a missing file, a file without "packages", or
# "packages: []" means a single package. Patterns
# may use "*" (one directory level) and "**" (any number of levels, including
# none), or be literal paths. A pattern starting with "!" excludes the
# directories it matches, wherever it appears in the list. Packages' own
# "workspaces" fields and nested pnpm-workspace.yaml files are ignored.
# Wildcards don't match names that start with "." and don't descend into
# node_modules or symbolic links, so a pattern with a name that starts with
# "." after a wildcard fails. There are no other default ignores. After the
# root, the list is sorted.
#
# Either way, a workspace is a directory with a package.json, and any other
# pattern ("..", braces, "?", character classes) fails rather than being
# misread. Workspace paths must not contain control characters.

set -euo pipefail

if ((BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 2))); then
  echo "::error::workspaces.sh needs bash 4.2 or later; this is bash $BASH_VERSION." >&2
  exit 1
fi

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

# --- Yarn --------------------------------------------------------------------

# yarn_workspace_children <root> <dir>
#
# Prints the directories (relative to <root>) matched by the "workspaces"
# patterns of <root>/<dir>/package.json that contain a package.json, sorted.
# Supports the array and {"packages": [...]} forms, with patterns "<dir>/*"
# and literal paths. Fails on any other pattern rather than misreading it.
yarn_workspace_children() {
  local root="$1" dir="$2" prefix pattern base child patterns
  local -a children=()
  if [[ "$dir" == "." ]]; then
    prefix=""
  else
    prefix="$dir/"
  fi

  patterns="$(jq -r '
    (.workspaces // [])
    | if type == "array" then . elif type == "object" then (.packages // []) else error("unsupported workspaces value") end
    | .[]
    | if type == "string" then . else error("workspace patterns must be strings") end
  ' "$root/$dir/package.json")" || {
    error "Could not read the workspaces of $(escape_data "$dir")/package.json."
    return 1
  }

  while IFS= read -r pattern; do
    [[ -n "$pattern" ]] || continue
    pattern="${pattern#./}"
    if [[ "$pattern" =~ (^|/)\.\.(/|$) ]]; then
      error "Unsupported workspace pattern '$(escape_data "$pattern")' in $(escape_data "$dir")/package.json: '..' is not supported."
      return 1
    elif [[ "$pattern" =~ ^[^*?{}!\[]+/\*$ ]]; then
      base="${pattern%/\*}"
      for child in "$root/$prefix$base"/*/; do
        [[ -d "$child" ]] || continue
        child="${child%/}"
        child="${child#"$root"/}"
        case "${child##*/}" in
          node_modules | .git | .yarn) continue ;;
        esac
        if [[ -f "$root/$child/package.json" ]]; then
          children+=("$child")
        fi
      done
    elif [[ "$pattern" =~ ^[^*?{}!\[]+$ ]]; then
      pattern="${pattern%/}"
      if [[ "$pattern" != "." && -f "$root/$prefix$pattern/package.json" ]]; then
        children+=("$prefix$pattern")
      fi
    else
      error "Unsupported workspace pattern '$(escape_data "$pattern")' in $(escape_data "$dir")/package.json. Only '<dir>/*' and literal paths are supported."
      return 1
    fi
  done <<<"$patterns"

  if ((${#children[@]} > 0)); then
    check_paths "${children[@]}" || return 1
    printf '%s\n' "${children[@]}" | LC_ALL=C sort -u
  fi
}

# yarn_check_root <root>: fails if the project has a pnpm-workspace.yaml.
# Without a "packageManager" field a project counts as Yarn, and a pnpm
# project's packages would then go unlisted.
yarn_check_root() {
  local root="$1"
  if [[ -e "$root/pnpm-workspace.yaml" || -L "$root/pnpm-workspace.yaml" ]]; then
    error "The project has a pnpm-workspace.yaml, but package.json doesn't name pnpm in packageManager. Set packageManager to pnpm@<version>."
    return 1
  fi
}

yarn_mode() {
  local root="$1"
  yarn_check_root "$root" || return 1
  if [[ "$(jq 'has("workspaces")' "$root/package.json")" == "true" ]]; then
    echo monorepo
  else
    echo single
  fi
}

yarn_list() {
  local root="$1"
  yarn_check_root "$root" || return 1
  declare -gA _visited_workspaces=([.]=1)
  _yarn_list_from "$root" "."
}

_yarn_list_from() {
  local root="$1" dir="$2" children child
  local -a new_children=()
  echo "$dir"
  children="$(yarn_workspace_children "$root" "$dir")" || return 1
  while IFS= read -r child; do
    [[ -n "$child" ]] || continue
    if [[ -z "${_visited_workspaces[$child]:-}" ]]; then
      _visited_workspaces[$child]=1
      new_children+=("$child")
    fi
  done <<<"$children"
  for child in ${new_children[@]+"${new_children[@]}"}; do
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

# pnpm_check_root <root>: fails if the root package.json has a "workspaces"
# field, which pnpm ignores.
pnpm_check_root() {
  local root="$1"
  if [[ -f "$root/package.json" && "$(jq 'has("workspaces")' "$root/package.json")" == "true" ]]; then
    error "package.json has a workspaces field, which pnpm ignores. List the packages in pnpm-workspace.yaml and remove the workspaces field."
    return 1
  fi
  if [[ -e "$root/pnpm-workspace.yml" ]]; then
    error "pnpm reads pnpm-workspace.yaml, not pnpm-workspace.yml. Rename the file."
    return 1
  fi
}

# pnpm_patterns <root>: prints the "packages" patterns of
# <root>/pnpm-workspace.yaml, one per line, or nothing if the file or the list
# is missing or empty.
pnpm_patterns() {
  local root="$1" file="$1/pnpm-workspace.yaml" json
  pnpm_check_root "$root" || return 1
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
  jq -rs '
    if length > 1 then error("more than one YAML document") end
    | (if length == 0 then null else .[0] end)
    | if . == null then [] elif type == "array" then . else error("packages must be a list") end
    | .[]
    | if type != "string" then error("package patterns must be strings")
      elif . == "" then error("package patterns must not be empty")
      elif test("[[:cntrl:]]") then error("package patterns must not contain control characters")
      else . end
  ' <<<"$json" || {
    error "Could not read the packages of pnpm-workspace.yaml."
    return 1
  }
}

# pnpm_pattern_regex <pattern>: prints an ERE that matches "/<path>" for each
# directory path (relative to the root, "" for the root) that <pattern>
# matches. Fails on unsupported patterns.
pnpm_pattern_regex() {
  local pattern="$1" segment regex="^" char i
  local -a segments
  if [[ "$pattern" == /* ]]; then
    error "Unsupported pattern '$(escape_data "$pattern")' in pnpm-workspace.yaml: absolute paths are not supported."
    return 1
  fi
  local unsupported='[][?{}()\\!]'
  if [[ "$pattern" =~ $unsupported ]]; then
    error "Unsupported pattern '$(escape_data "$pattern")' in pnpm-workspace.yaml. Only '*', '**', literal paths and a leading '!' are supported."
    return 1
  fi
  local wildcard=false
  IFS=/ read -ra segments <<<"$pattern"
  for segment in "${segments[@]}"; do
    if [[ -z "$segment" || "$segment" == "." || "$segment" == ".." ]]; then
      error "Unsupported pattern '$(escape_data "$pattern")' in pnpm-workspace.yaml: empty, '.' and '..' path segments are not supported."
      return 1
    fi
    # Wildcards skip names that start with ".", so such a name after a
    # wildcard would never match.
    if [[ "$segment" == *'*'* ]]; then
      wildcard=true
    fi
    if [[ "$segment" == .* && "$wildcard" == true ]]; then
      error "Unsupported pattern '$(escape_data "$pattern")' in pnpm-workspace.yaml: names that start with '.' are not supported in or after a wildcard."
      return 1
    fi
    if [[ "$segment" == "**" ]]; then
      regex+="(/[^/]+)*"
      continue
    fi
    regex+="/"
    for ((i = 0; i < ${#segment}; i++)); do
      char="${segment:i:1}"
      case "$char" in
        '*')
          [[ "$regex" == *'[^/]*' ]] || regex+='[^/]*'
          ;;
        '.' | '^' | '$' | '+' | '|')
          regex+="\\$char"
          ;;
        *)
          regex+="$char"
          ;;
      esac
    done
  done
  printf '%s$\n' "$regex"
}

# pnpm_candidates <root> <pattern>: prints, NUL-separated, the directories
# (relative to <root>, without "./") that <pattern> could match: its literal
# leading directory and the directories under it, down to the depth the
# pattern allows. Skips node_modules, names that start with "." and symbolic
# links.
pnpm_candidates() {
  local root="$1" pattern="$2" prefix="" segment rest=0 globstar=false path start
  local -a segments depth=()
  IFS=/ read -ra segments <<<"$pattern"
  for segment in "${segments[@]}"; do
    if ((rest == 0)) && [[ "$segment" != *'*'* ]]; then
      prefix+="${prefix:+/}$segment"
    else
      rest=$((rest + 1))
      [[ "$segment" != "**" ]] || globstar=true
    fi
  done
  start="$root${prefix:+/$prefix}"
  [[ -d "$start" ]] || return 0
  printf '%s\0' "${prefix:-.}"
  ((rest > 0)) || return 0
  [[ "$globstar" == true ]] || depth=(-maxdepth "$rest")
  while IFS= read -r -d '' path; do
    path="${path#"$root"/}"
    printf '%s\0' "$path"
  done < <(find "$start" -mindepth 1 ${depth[@]+"${depth[@]}"} \( -name node_modules -o -name '.*' \) -prune -o -type d -print0)
}

# pnpm_normalize <pattern>: prints <pattern> without leading "./" and
# trailing "/" ("" for the root).
pnpm_normalize() {
  local pattern="$1"
  while [[ "$pattern" == ./* ]]; do
    pattern="${pattern#./}"
  done
  while [[ "$pattern" == */ ]]; do
    pattern="${pattern%/}"
  done
  [[ "$pattern" != "." ]] || pattern=""
  printf '%s' "$pattern"
}

# A monorepo if a pattern, other than "!" ones, names something other than
# the root.
pnpm_mode() {
  local root="$1" patterns pattern
  patterns="$(pnpm_patterns "$root")" || return 1
  while IFS= read -r pattern; do
    [[ "$pattern" != '!'* ]] || continue
    if [[ -n "$(pnpm_normalize "$pattern")" ]]; then
      echo monorepo
      return 0
    fi
  done <<<"$patterns"
  echo single
}

pnpm_list() {
  local root="$1" patterns pattern regex path
  local -a include=() exclude=()
  local -A matched=()
  patterns="$(pnpm_patterns "$root")" || return 1

  echo "."
  [[ -n "$patterns" ]] || return 0

  while IFS= read -r pattern; do
    local negated=false
    if [[ "$pattern" == '!'* ]]; then
      negated=true
      pattern="${pattern#!}"
    fi
    pattern="$(pnpm_normalize "$pattern")"
    if [[ -z "$pattern" ]]; then
      # The root is always a workspace and is never excluded.
      continue
    fi
    regex="$(pnpm_pattern_regex "$pattern")" || return 1
    if [[ "$negated" == true ]]; then
      exclude+=("$regex")
    else
      include+=("$pattern" "$regex")
    fi
  done <<<"$patterns"

  local i
  for ((i = 0; i < ${#include[@]}; i += 2)); do
    pattern="${include[i]}"
    regex="${include[i + 1]}"
    while IFS= read -r -d '' path; do
      [[ "$path" != "." ]] || continue
      [[ "/$path" =~ $regex ]] || continue
      [[ -f "$root/$path/package.json" ]] || continue
      matched[$path]=1
    done < <(pnpm_candidates "$root" "$pattern")
  done

  local -a paths=()
  for path in ${matched[@]+"${!matched[@]}"}; do
    for regex in ${exclude[@]+"${exclude[@]}"}; do
      if [[ "/$path" =~ $regex ]]; then
        continue 2
      fi
    done
    paths+=("$path")
  done

  if ((${#paths[@]} > 0)); then
    check_paths "${paths[@]}" || return 1
    printf '%s\n' "${paths[@]}" | LC_ALL=C sort
  fi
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
