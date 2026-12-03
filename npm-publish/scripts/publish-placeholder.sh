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
# is private, has an invalid name, sets `publishConfig.access` to
# "restricted", has a version on npm other than 0.0.0, or has a 0.0.0 that
# isn't a placeholder. npm is asked logged in, so that a restricted package
# the user can see isn't taken for a new one. After confirmation, publishes
# <name>@0.0.0 with `--access public`, containing only package.json and
# README.md, and deprecates that version. A package whose only version on npm
# is a placeholder 0.0.0 is only deprecated, so running the script again
# finishes a run that stopped partway. A package that fails
# doesn't stop the others; the script lists the failures at the end and exits
# with an error. Nothing from the repository is run, and no .npmrc file other
# than the user's and the global one applies: the placeholder is built and
# published from a new temporary directory.

set -euo pipefail

if (($# == 0)) || [[ "$1" == "-h" || "$1" == "--help" ]]; then
  sed -n '4,27s/^# \{0,1\}//p' "$0"
  exit $(($# == 0))
fi

registry=https://registry.npmjs.org
version=0.0.0
deprecation="Placeholder published to set up trusted publishing. It contains no code; install a later version."

for tool in jq npm; do
  if ! command -v "$tool" >/dev/null; then
    echo "error: $tool is required." >&2
    exit 1
  fi
done

# npm's rules for new package names: lower case, and no `~`, `'`, `!`, `(`,
# `)` or `*`.
name_pattern='^(@[a-z0-9-][a-z0-9._-]*/)?[a-z0-9-][a-z0-9._-]*$'

work="$(mktemp -d "${TMPDIR:-/tmp}/publish-placeholder.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT
# npm loads the .npmrc next to the nearest package.json above its working
# directory as project configuration. With a package.json of its own here,
# npm doesn't look further up, for example in /tmp, where anyone could put a
# package.json and an .npmrc that sets a proxy and reads the npm token.
echo '{}' >"$work/package.json"

# Usage: set_options <name>
# Sets `options` to pin npm to the registry for <name>.
set_options() {
  options=(--registry "$registry")
  if [[ "$1" == @*/* ]]; then
    # --registry doesn't override a scope's registry.
    options+=("--${1%%/*}:registry=$registry")
  fi
}

# Usage: npm_view <spec> <field>
# Prints <field> of <spec> as npm reports it to the logged-in user, one value
# per line, or nothing if npm has no match (E404). Fails on any other error,
# so that an outage can't read as "not on npm". Unlike the action's
# npm-view.sh, runs with the user's environment and configuration: their
# login, and any proxy or version manager they need.
npm_view() {
  local name="$1" output status
  if [[ "$name" == ?*@* ]]; then
    name="${name%@*}"
  fi
  set_options "$name"
  set +e
  output="$(cd "$work" && npm view "${options[@]}" --workspaces false --json -- "$1" "$2" 2>"$work/npm-error")"
  status=$?
  set -e
  if ((status == 0)); then
    jq --raw-output 'if type == "array" then .[] else . end // empty' <<<"$output"
    return 0
  fi
  if [[ "$(jq --raw-output '.error.code? // empty' <<<"$output" 2>/dev/null)" == "E404" ]]; then
    return 0
  fi
  echo "error: 'npm view $1 $2' failed with exit code $status: $output" >&2
  cat "$work/npm-error" >&2
  return 1
}

set_options ""
if ! user="$(cd "$work" && npm whoami "${options[@]}")"; then
  echo "error: not logged in to $registry. Run \`npm login\` first." >&2
  exit 1
fi

names=()
# For each package: "publish" (not on npm) or "deprecate" (only 0.0.0 on npm).
actions=()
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
  # The placeholder is published with --access public, and a package's access
  # applies to all its versions.
  if [[ "$(jq '.publishConfig.access? == "restricted"' "$manifest")" == "true" ]]; then
    echo "error: $name ($manifest) is restricted. The placeholder would make it public." >&2
    exit 1
  fi
  for other in "${names[@]+"${names[@]}"}"; do
    if [[ "$other" == "$name" ]]; then
      echo "error: $name is given twice." >&2
      exit 1
    fi
  done
  # npm reports a restricted package only to a user who can read it, and a
  # user who can't read a package can't publish to it either. An unpublished
  # package reads as not on npm too; npm refuses 0.0.0 if it was ever
  # published.
  published="$(npm_view "$name" versions)"
  if [[ -z "$published" ]]; then
    action=publish
  elif [[ "$published" == "$version" ]]; then
    description="$(npm_view "$name@$version" description)"
    if [[ "$description" != Placeholder.* ]]; then
      echo "error: $name@$version on npm isn't a placeholder." >&2
      exit 1
    fi
    action=deprecate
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
echo "Will publish $version of these packages as a placeholder and deprecate it, or only"
echo "deprecate it where it is already on npm:"
for i in "${!names[@]}"; do
  echo "  ${names[i]} (${actions[i]})"
done
if ! read -r -p "Continue? [y/N] " answer; then
  echo
  echo "error: no answer (is stdin a terminal?). Nothing published." >&2
  exit 1
fi
if [[ "$answer" != "y" && "$answer" != "Y" ]]; then
  echo "Nothing published."
  exit 1
fi

failed=()
for i in "${!names[@]}"; do
  name="${names[i]}"
  set_options "$name"
  if [[ "${actions[i]}" == "publish" ]]; then
    echo "Publishing $name@$version."
    if ! (cd "$work/$i" && npm publish "${options[@]}" --access public --tag latest --provenance=false); then
      echo "error: publishing $name@$version failed." >&2
      failed+=("$name")
      continue
    fi
  fi
  echo "Deprecating $name@$version."
  if ! (cd "$work" && npm deprecate "${options[@]}" -- "$name@$version" "$deprecation"); then
    echo "error: deprecating $name@$version failed." >&2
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
echo "Done. Configure each package's trusted publisher on npmjs.com within 2 days of the"
echo "release that first publishes it: npm expires a configuration that hasn't published by then."
printf '  https://www.npmjs.com/package/%s/access\n' "${names[@]}"
