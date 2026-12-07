#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Sourced by the scripts that run on a workstation, logged in to npm:
# publish-placeholder.sh, deprecate-placeholder.sh and
# configure-trusted-publisher.sh. Not for CI.
#
# Unlike the action's npm-view.sh, these run npm with the user's environment
# and configuration: their login, and any proxy or version manager they need.
# npm always runs in a new temporary directory with a package.json of its own,
# so that no .npmrc applies other than the user's and the global one.
#
# Sets globals for the scripts that source it.
# shellcheck disable=SC2034

registry=https://registry.npmjs.org
version=0.0.0
# A stub version the registry creates for some new packages: npm documents it
# for a package's first staged version, and created it on 2026-12-04 for new
# packages published with a plain `npm publish`.
stub_version=0.0.0-stage
deprecation="Placeholder published to set up trusted publishing. It contains no code; install a later version."

# npm's rules for new package names: lower case, and no `~`, `'`, `!`, `(`,
# `)` or `*`.
name_pattern='^(@[a-z0-9-][a-z0-9._-]*/)?[a-z0-9-][a-z0-9._-]*$'

# Usage: usage <script>
# Prints the comment block at the top of <script>, from line 4.
usage() {
  awk 'NR < 4 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$1"
}

# Usage: version_at_least <version> <minimum>
version_at_least() {
  local IFS=. i
  local -a have want
  read -r -a have <<<"${1%%[-+]*}"
  read -r -a want <<<"$2"
  for i in 0 1 2; do
    if ((10#${have[i]:-0} > 10#${want[i]:-0})); then
      return 0
    fi
    if ((10#${have[i]:-0} < 10#${want[i]:-0})); then
      return 1
    fi
  done
}

# Usage: setup
# Checks for jq and npm, creates the temporary directory `work` (removed on
# exit), and sets `user` to the npm user that is logged in. Exits if nobody
# is logged in.
setup() {
  local tool
  for tool in jq npm; do
    if ! command -v "$tool" >/dev/null; then
      echo "error: $tool is required." >&2
      exit 1
    fi
  done

  work="$(mktemp -d "${TMPDIR:-/tmp}/npm-placeholder.XXXXXX")"
  trap 'rm -rf -- "$work"' EXIT
  # npm loads the .npmrc next to the nearest package.json above its working
  # directory as project configuration. With a package.json of its own here,
  # npm doesn't look further up, for example in /tmp, where anyone could put a
  # package.json and an .npmrc that sets a proxy and reads the npm token.
  echo '{}' >"$work/package.json"

  registry_options ""
  if ! user="$(cd "$work" && npm whoami "${options[@]}")"; then
    echo "error: not logged in to $registry. Run \`npm login\` first." >&2
    exit 1
  fi
}

# Usage: require_npm <minimum version>
# Exits unless npm is <minimum version> or later. Call it after setup.
require_npm() {
  local npm_version
  npm_version="$(cd "$work" && npm --version)"
  if [[ ! "$npm_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+([-+].*)?$ ]]; then
    # shellcheck disable=SC2016 # Literal backticks in the message.
    printf 'error: npm %s or later is required; `npm --version` printed %q.\n' "$1" "$npm_version" >&2
    exit 1
  fi
  if ! version_at_least "$npm_version" "$1"; then
    echo "error: npm $1 or later is required; found $npm_version." >&2
    exit 1
  fi
}

# Usage: registry_options <name>
# Sets `options` to pin npm to the registry for <name>.
registry_options() {
  options=(--registry "$registry")
  if [[ "$1" == @*/* ]]; then
    # --registry doesn't override a scope's registry.
    options+=("--${1%%/*}:registry=$registry")
  fi
}

# Usage: npm_view <spec> <field> [<status>]
# Prints <field> of <spec> as npm reports it to the logged-in user, one value
# per line, or nothing if npm has no match (E404), in which case it returns
# <status> (default 0). Fails on any other error, so that an outage can't read
# as "not on npm". `npm view` always asks the registry rather than npm's
# cache.
npm_view() {
  local name="$1" output status
  if [[ "$name" == ?*@* ]]; then
    name="${name%@*}"
  fi
  registry_options "$name"
  set +e
  output="$(cd "$work" && npm view "${options[@]}" --workspaces false --json -- "$1" "$2" 2>"$work/npm-error")"
  status=$?
  set -e
  if ((status == 0)); then
    jq --raw-output 'if type == "array" then .[] else . end // empty' <<<"$output"
    return 0
  fi
  if [[ "$(jq --raw-output '.error.code? // empty' <<<"$output" 2>/dev/null)" == "E404" ]]; then
    return "${3:-0}"
  fi
  echo "error: 'npm view $1 $2' failed with exit code $status: $output" >&2
  cat "$work/npm-error" >&2
  return 1
}

# Usage: read_versions <name>
# Sets `live` to the versions of <name> on npm, one per line, without the stub
# the registry may create for a new package, and `stub` to "true" if
# that stub is there. Any 0.0.0-stage counts as the stub, as in the action's
# never-published.sh. npm reports a restricted package only to a user who can
# read it. An unpublished package reads as not on npm.
read_versions() {
  local all
  all="$(npm_view "$1" versions)"
  live="$(grep -vxF -- "$stub_version" <<<"$all" || true)"
  stub=false
  if grep -qxF -- "$stub_version" <<<"$all"; then
    stub=true
  fi
}

# Usage: read_placeholder <name>
# Sets `placeholder` to "true" if <name>@0.0.0 on npm is a placeholder, "false"
# if npm finds it but it isn't, and "missing" if npm doesn't find it: for a few
# minutes after a publish, npm can list 0.0.0 among the versions and still not
# find it. Exits if npm can't be asked. Call it as a command, not in a
# command substitution, from which neither `placeholder` nor the exit would
# reach the caller.
read_placeholder() {
  local description status
  # 10 on E404. npm_view's other failures return 1, or jq's 2 to 5 through the
  # `set -e` npm_view restores. Not `|| status=$?`, which would turn `set -e`
  # off inside npm_view.
  set +e
  description="$(npm_view "$1@$version" description 10)"
  status=$?
  set -e
  if ((status == 10)); then
    placeholder=missing
    return 0
  elif ((status != 0)); then
    exit "$status"
  fi
  placeholder=false
  if [[ "$description" == Placeholder.* ]]; then
    placeholder=true
  fi
}

# Usage: read_package <directory>
# Sets `manifest` and `name` for the package in <directory>. Exits if it has
# no package.json, has an invalid name, is private, sets
# `publishConfig.access` to "restricted", or is already in `names`.
read_package() {
  local other
  manifest="$1/package.json"
  if [[ ! -f "$manifest" ]]; then
    echo "error: $manifest not found." >&2
    exit 1
  fi
  name="$(jq --raw-output '.name // ""' "$manifest")"
  if [[ ! "$name" =~ $name_pattern || ${#name} -gt 214 ]]; then
    printf 'error: invalid package name in %s: %q\n' "$manifest" "$name" >&2
    exit 1
  fi
  if [[ "$(jq '.private == true' "$manifest")" == "true" ]]; then
    echo "error: $name ($manifest) is private." >&2
    exit 1
  fi
  # The action publishes only public packages, and the placeholder is
  # published with --access public, which applies to all of a package's
  # versions.
  if [[ "$(jq '.publishConfig.access? == "restricted"' "$manifest")" == "true" ]]; then
    echo "error: $name ($manifest) is restricted. The action publishes only public packages." >&2
    exit 1
  fi
  # shellcheck disable=SC2154 # `names` is the caller's.
  for other in "${names[@]+"${names[@]}"}"; do
    if [[ "$other" == "$name" ]]; then
      echo "error: $name is given twice." >&2
      exit 1
    fi
  done
}

# Usage: confirm
# Asks to continue. Exits unless the answer is y.
confirm() {
  local answer
  if ! read -r -p "Continue? [y/N] " answer; then
    echo
    echo "error: no answer (is stdin a terminal?). Nothing done." >&2
    exit 1
  fi
  if [[ "$answer" != "y" && "$answer" != "Y" ]]; then
    echo "Nothing done."
    exit 1
  fi
}
