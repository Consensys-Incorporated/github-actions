#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Usage: deprecate-placeholder.sh <package directory>...
#
# Deprecates the placeholder 0.0.0 of each package, once stage-placeholder.sh
# has staged it and it has been approved on npmjs.com. Also deprecates the
# 0.0.0-stage stub the registry creates for a new package that is staged.
#
# Run it on a workstation, logged in to npm (`npm login`) as a user who can
# deprecate the packages. npm asks for two-factor authentication for each
# package if the account requires it for writes. Not for CI.
#
# For each directory, reads `name` from its package.json, and fails before
# deprecating anything if the package is private, has an invalid name, sets
# `publishConfig.access` to "restricted", has a 0.0.0 on npm that isn't a
# placeholder, or has versions on npm but no 0.0.0. A package whose 0.0.0
# isn't on npm yet (not approved yet, or not yet visible) is listed, and the
# others go on. A package whose placeholder is already deprecated with the
# placeholder message is skipped. After confirmation, deprecates the rest. A
# package that fails doesn't stop the others. If any package failed or wasn't
# on npm yet, the script lists them at the end and exits with an error;
# running it again later with the same arguments finishes the job.

set -euo pipefail

# shellcheck source-path=SCRIPTDIR source=workstation.sh
source "$(dirname "${BASH_SOURCE[0]}")/workstation.sh"

if (($# == 0)) || [[ "$1" == "-h" || "$1" == "--help" ]]; then
  usage "$0"
  exit $(($# == 0))
fi

setup ""

names=()
# For each package: "deprecate", "deprecated" (already) or "not on npm".
actions=()
# For each package to deprecate: the versions, as an npm range.
ranges=()
for dir in "$@"; do
  read_package "$dir"
  read_versions "$name"
  range=""
  if grep -qxF -- "$version" <<<"$live"; then
    read_placeholder "$name"
    if [[ "$placeholder" != "true" ]]; then
      echo "error: $name@$version on npm isn't a placeholder." >&2
      exit 1
    fi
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
  elif [[ -z "$live" ]]; then
    action="not on npm"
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
  echo "Approve their staged versions on npmjs.com, or stage them with stage-placeholder.sh," >&2
  echo "then run this script again. An approved version can take a few minutes to appear." >&2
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
