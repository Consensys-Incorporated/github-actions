#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Usage: stage-placeholder.sh <package directory>...
#
# Stages version 0.0.0 of each package as an empty placeholder, so that the
# package exists on npm and its trusted publisher can be configured before its
# first release. The action can publish only packages that are already on npm.
# This is the first of two steps: once the staged versions are approved on
# npmjs.com, deprecate-placeholder.sh deprecates them.
#
# Run it on a workstation, logged in to npm (`npm login`) as a user who can
# publish new packages in the package's scope. Requires npm 11.15.0 or later.
# Staging doesn't ask for two-factor authentication; approving does, once for
# a batch of up to 100 versions. Not for CI.
#
# For each directory, reads `name`, `description`, `license` and `repository`
# from its package.json, and fails before staging anything if the package is
# private, has an invalid name, sets `publishConfig.access` to "restricted",
# has versions on npm but no 0.0.0 (not counting the 0.0.0-stage stub the
# registry creates for a new package), or has a 0.0.0 that isn't a
# placeholder. npm is asked logged in, so that a restricted package the user
# can see isn't taken for a new one. A package whose 0.0.0 is already on npm,
# or already staged, is skipped, so running the script again finishes a run
# that stopped partway. After confirmation, stages <name>@0.0.0 with
# `npm stage publish --access public`, containing only package.json and
# README.md. A package that fails doesn't stop the others; the script lists
# the failures at the end and exits with an error. Nothing from the repository
# is run: the placeholder is built and staged from a new temporary directory.

set -euo pipefail

# shellcheck source-path=SCRIPTDIR source=workstation.sh
source "$(dirname "${BASH_SOURCE[0]}")/workstation.sh"

if (($# == 0)) || [[ "$1" == "-h" || "$1" == "--help" ]]; then
  usage "$0"
  exit $(($# == 0))
fi

setup 11.15.0

# Versions staged and not yet approved or rejected, as "<name>@<version>"
# lines. `npm stage list` takes only --registry.
if ! staged="$(cd "$work" && npm stage list --registry "$registry" --json)"; then
  echo "error: 'npm stage list' failed." >&2
  exit 1
fi
staged="$(jq --raw-output '.[]? | select(.status == "staged" or .status == "validating")
  | "\(.packageName)@\(.version)"' <<<"${staged:-[]}")"

names=()
# For each package: "stage", "staged" (already staged) or "on npm".
actions=()
for dir in "$@"; do
  read_package "$dir"
  read_versions "$name"
  if grep -qxF -- "$version" <<<"$live"; then
    # Later releases don't matter: the placeholder is there.
    read_placeholder "$name"
    if [[ "$placeholder" != "true" ]]; then
      echo "error: $name@$version on npm isn't a placeholder." >&2
      exit 1
    fi
    action="on npm"
  elif [[ -z "$live" ]]; then
    if grep -qxF -- "$name@$version" <<<"$staged"; then
      action=staged
    else
      action=stage
    fi
  else
    echo "error: $name has versions on npm other than $version. It doesn't need a placeholder." >&2
    exit 1
  fi

  package="$work/${#names[@]}"
  mkdir -p "$package"
  jq --arg version "$version" '{
    name,
    version: $version,
    description: ("Placeholder." + (if .description then " " + .description else "" end)),
    license,
    repository
  } | with_entries(select(.value != null))' "$manifest" >"$package/package.json"
  {
    echo "# $name"
    echo
    echo "Version $version of this package is a placeholder, published so that its trusted publisher"
    echo "could be configured on npm before its first release. It contains no code."
  } >"$package/README.md"
  names+=("$name")
  actions+=("$action")
done

echo "Logged in to $registry as $user."
echo "Will stage $version of these packages as a placeholder, except where it is already"
echo "staged or on npm:"
for i in "${!names[@]}"; do
  echo "  ${names[i]} (${actions[i]})"
done
next_steps() {
  echo "Next, approve the staged versions on npmjs.com, under your account's staged packages, where"
  echo "one two-factor check covers a batch of up to 100. Then, once they are on npm, run"
  echo "deprecate-placeholder.sh with the same arguments."
}
if [[ " ${actions[*]} " != *" stage "* ]]; then
  echo "Nothing to stage."
  next_steps
  exit 0
fi
confirm

failed=()
for i in "${!names[@]}"; do
  if [[ "${actions[i]}" != "stage" ]]; then
    continue
  fi
  name="${names[i]}"
  registry_options "$name"
  echo "Staging $name@$version."
  if ! (cd "$work/$i" && npm stage publish "${options[@]}" --access public --tag latest --provenance=false); then
    echo "error: staging $name@$version failed." >&2
    failed+=("$name")
  fi
done

echo
if ((${#failed[@]} > 0)); then
  echo "These packages failed:" >&2
  printf '  %s\n' "${failed[@]}" >&2
  echo "Run the script again with the same arguments to finish them." >&2
  exit 1
fi
echo "Done."
next_steps
