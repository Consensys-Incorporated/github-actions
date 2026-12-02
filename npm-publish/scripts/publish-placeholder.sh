#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Usage: publish-placeholder.sh <package directory>...
#
# Publishes version 0.0.0 of each package as an empty placeholder, so that the
# package exists on npm and its trusted publisher can be configured before its
# first release. The action can publish only packages that are already on npm.
#
# Run it on a workstation, logged in to npm (`npm login`) as a user who can
# publish new packages in the package's scope; npm asks for a one-time
# password if the account requires one. Not for CI.
#
# For each directory, reads `name`, `description`, `license` and `repository`
# from its package.json, and fails before publishing anything if the package
# is private, has an invalid name, or is already on npm. After confirmation,
# publishes <name>@0.0.0 with `--access public`, containing only package.json
# and README.md, and deprecates that version. Nothing from the repository is
# run, and its .npmrc files don't apply: the placeholder is built and
# published from a temporary directory.

set -euo pipefail

if (($# == 0)) || [[ "$1" == "-h" || "$1" == "--help" ]]; then
  sed -n '4,20s/^# \{0,1\}//p' "$0"
  exit $(($# == 0))
fi

script_path="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
registry=https://registry.npmjs.org
version=0.0.0
deprecation="Placeholder published to set up trusted publishing. It contains no code; install a later version."

for tool in jq npm; do
  if ! command -v "$tool" >/dev/null; then
    echo "error: $tool is required." >&2
    exit 1
  fi
done

# npm's rules for new package names: lower case only.
name_pattern='^(@[a-z0-9~-][a-z0-9._~-]*/)?[a-z0-9~-][a-z0-9._~-]*$'

work="$(mktemp -d "${TMPDIR:-/tmp}/publish-placeholder.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT

names=()
for dir in "$@"; do
  manifest="$dir/package.json"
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
  for other in "${names[@]+"${names[@]}"}"; do
    if [[ "$other" == "$name" ]]; then
      echo "error: $name is given twice." >&2
      exit 1
    fi
  done
  # Fails if npm can't be reached, rather than reporting "not on npm".
  if [[ -n "$("$script_path/npm-view.sh" "$name")" ]]; then
    echo "error: $name is already on npm. It doesn't need a placeholder." >&2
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
done

if ! user="$(cd "$work" && npm whoami --registry "$registry")"; then
  echo "error: not logged in to $registry. Run \`npm login\` first." >&2
  exit 1
fi

echo "Logged in to $registry as $user."
echo "Will publish $version of these packages as placeholders, and deprecate it:"
printf '  %s\n' "${names[@]}"
read -r -p "Continue? [y/N] " answer
if [[ "$answer" != "y" && "$answer" != "Y" ]]; then
  echo "Nothing published."
  exit 1
fi

for i in "${!names[@]}"; do
  name="${names[i]}"
  options=(--registry "$registry")
  if [[ "$name" == @*/* ]]; then
    # --registry doesn't override a scope's registry.
    options+=("--${name%%/*}:registry=$registry")
  fi
  echo "Publishing $name@$version."
  (cd "$work/$i" && npm publish "${options[@]}" --access public --tag latest --provenance=false)
  echo "Deprecating $name@$version."
  (cd "$work" && npm deprecate "${options[@]}" -- "$name@$version" "$deprecation")
done

echo
echo "Done. Configure each package's trusted publisher on npmjs.com within 2 days of the"
echo "release that first publishes it: npm expires a configuration that hasn't published by then."
printf '  https://www.npmjs.com/package/%s/access\n' "${names[@]}"
