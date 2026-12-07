#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Usage: deprecate-placeholder.sh <package directory>...
#
# Deprecates the placeholder 0.0.0 of each package, once publish-placeholder.sh
# has published it. Also deprecates the 0.0.0-stage stub that the registry may
# create for a new package.
#
# Run it on a workstation, logged in to npm (`npm login`) as a user who can
# deprecate the packages. npm asks for two-factor authentication for each
# package if the account requires it for writes. Not for CI.
#
# For each directory, reads `name` from its package.json, and fails before
# deprecating anything if the package is private, has an invalid name, sets
# `publishConfig.access` to "restricted", has a 0.0.0 on npm that isn't a
# placeholder, or has versions on npm but no 0.0.0. A package whose 0.0.0 isn't
# on npm yet (a new version can take a few minutes to appear, and npm may list
# it among the versions before it can look it up) is listed, and the others go
# on. A package whose placeholder is already deprecated with the
# placeholder message is skipped. After confirmation, deprecates the rest. A
# package that fails doesn't stop the others. If any package failed or wasn't on
# npm yet, the script lists them at the end and exits with an error; running it
# again later with the same arguments finishes the job.

set -euo pipefail

# shellcheck source-path=SCRIPTDIR source=workstation.sh
source "$(dirname "${BASH_SOURCE[0]}")/workstation.sh"

if (($# == 0)) || [[ "$1" == "-h" || "$1" == "--help" ]]; then
  usage "$0"
  exit $(($# == 0))
fi

setup

names=()
# For each package: "deprecate", "deprecated" (already) or "not on npm".
actions=()
# For each package to deprecate: the versions, as an npm range.
ranges=()
for dir in "$@"; do
  read_package "$dir"
  read_versions "$name"
  range=""
  placeholder=""
  if grep -qxF -- "$version" <<<"$live"; then
    read_placeholder "$name"
  fi
  if [[ -z "$live" || "$placeholder" == "missing" ]]; then
    # Not published, or not visible yet: npm may list a new 0.0.0 among the
    # versions before it can look it up.
    action="not on npm"
  elif [[ "$placeholder" == "false" ]]; then
    echo "error: $name@$version on npm isn't a placeholder." >&2
    exit 1
  elif [[ "$placeholder" == "true" ]]; then
    targets=("$version")
    if [[ "$stub" == "true" ]]; then
      targets=("$stub_version" "$version")
    fi
    for target in "${targets[@]}"; do
      message="$(npm_view "$name@$target" deprecated)"
      if [[ "$message" != "$deprecation" ]]; then
        range="${range:+$range || }$target"
      fi
    done
    action=deprecate
    if [[ -z "$range" ]]; then
      action=deprecated
    fi
  else
    echo "error: $name has versions on npm but no $version placeholder." >&2
    exit 1
  fi
  names+=("$name")
  actions+=("$action")
  ranges+=("$range")
done

echo "Logged in to $registry as $user."
echo "Will deprecate the placeholder $version of these packages, and the $stub_version stub"
echo "where there is one:"
for i in "${!names[@]}"; do
  if [[ "${actions[i]}" == "deprecate" ]]; then
    echo "  ${names[i]} (deprecate ${ranges[i]})"
  else
    echo "  ${names[i]} (${actions[i]})"
  fi
done
if [[ " ${actions[*]} " == *" deprecate "* ]]; then
  confirm
fi

failed=()
pending=()
for i in "${!names[@]}"; do
  name="${names[i]}"
  case "${actions[i]}" in
    "not on npm")
      pending+=("$name")
      continue
      ;;
    deprecated) continue ;;
  esac
  registry_options "$name"
  echo "Deprecating $name@${ranges[i]}."
  if ! (cd "$work" && npm deprecate "${options[@]}" -- "$name@${ranges[i]}" "$deprecation"); then
    echo "error: deprecating $name@${ranges[i]} failed." >&2
    failed+=("$name")
  fi
done

echo
status=0
if ((${#pending[@]} > 0)); then
  echo "These packages have no $version on npm yet:" >&2
  printf '  %s\n' "${pending[@]}" >&2
  echo "A version that was just published can take a few minutes to appear. Run this script" >&2
  echo "again later, or publish-placeholder.sh first if their placeholders weren't published." >&2
  status=1
fi
if ((${#failed[@]} > 0)); then
  echo "These packages failed:" >&2
  printf '  %s\n' "${failed[@]}" >&2
  echo "Run the script again with the same arguments to finish them." >&2
  status=1
fi
if ((status != 0)); then
  exit "$status"
fi
echo "Done. Configure each package's trusted publisher within 2 days of the release that first"
echo "publishes it: npm expires a configuration that hasn't published by then."
printf '  https://www.npmjs.com/package/%s/access\n' "${names[@]}"
