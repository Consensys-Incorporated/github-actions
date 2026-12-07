#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Usage: publish-placeholder.sh <package directory>...
#
# Publishes version 0.0.0 of each package as an empty placeholder, so that the
# package exists on npm and its trusted publisher can be configured before its
# first release. The action can publish only packages that are already on npm.
# This is the first of two steps: once the versions are on npm, which can take
# a few minutes, deprecate-placeholder.sh deprecates them.
#
# Run it on a workstation, logged in to npm (`npm login`) as a user who can
# publish new packages in the package's scope. npm asks for two-factor
# authentication for each package if the account requires it for writes. Not
# for CI.
#
# For each directory, reads `name`, `description`, `license` and `repository`
# from its package.json, and fails before publishing anything if the package
# is private, has an invalid name, sets `publishConfig.access` to
# "restricted", has versions on npm but no 0.0.0 (not counting the
# 0.0.0-stage stub the registry may create for a new package), or has a 0.0.0
# that isn't a placeholder. npm is asked logged in, so that a restricted
# package the user can see isn't taken for a new one. A package whose 0.0.0 is
# already on npm is skipped, so running the script again finishes a run that
# stopped partway. After confirmation, publishes <name>@0.0.0 with
# `--access public`, containing only package.json and README.md. A package
# that fails doesn't stop the others; the script lists the failures at the
# end and exits with an error. Nothing from the repository is run: the
# placeholder is built and published from a new temporary directory.

set -euo pipefail

# shellcheck source-path=SCRIPTDIR source=workstation.sh
source "$(dirname "${BASH_SOURCE[0]}")/workstation.sh"

if (($# == 0)) || [[ "$1" == "-h" || "$1" == "--help" ]]; then
  usage "$0"
  exit $(($# == 0))
fi

setup ""

names=()
# For each package: "publish" or "on npm".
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
    action=publish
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
echo "Will publish $version of these packages as a placeholder, except where it is already"
echo "on npm:"
for i in "${!names[@]}"; do
  echo "  ${names[i]} (${actions[i]})"
done
next_steps() {
  echo "Next, run deprecate-placeholder.sh with the same arguments. A version that was just"
  echo "published can take a few minutes to appear; that script lists any it can't see yet."
}
if [[ " ${actions[*]} " != *" publish "* ]]; then
  echo "Nothing to publish."
  next_steps
  exit 0
fi
confirm

failed=()
for i in "${!names[@]}"; do
  if [[ "${actions[i]}" != "publish" ]]; then
    continue
  fi
  name="${names[i]}"
  registry_options "$name"
  echo "Publishing $name@$version."
  if ! (cd "$work/$i" && npm publish "${options[@]}" --access public --tag latest --provenance=false); then
    echo "error: publishing $name@$version failed." >&2
    failed+=("$name")
  fi
done

echo
if ((${#failed[@]} > 0)); then
  echo "These packages failed:" >&2
  printf '  %s\n' "${failed[@]}" >&2
  echo "Run the script again with the same arguments to finish them. A 0.0.0 that was" >&2
  echo "published moments ago may not be visible yet, and npm refuses to publish it again:" >&2
  echo "wait a few minutes first." >&2
  exit 1
fi
echo "Done."
next_steps
