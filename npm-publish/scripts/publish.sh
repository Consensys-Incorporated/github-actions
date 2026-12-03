#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Publishes or packs the package in the current directory. Run by main.sh,
# in the package's directory, after it checked that the package is on npm and,
# with DRY_RUN=false, that OIDC is available.
#
# Modes:
#   - DRY_RUN=true: pack.
#   - DRY_RUN=false: staged publish with OIDC, with provenance if the
#     repository is public.
#
# Environment: PUBLISH_NPM_TAG, DRY_RUN, ROOT_YARN_VERSION,
# ACTIONS_ID_TOKEN_REQUEST_URL, REPOSITORY_VISIBILITY, PACK_DIR (where to
# write tarballs), GITHUB_STEP_SUMMARY.

set -euo pipefail

script_path="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

# shellcheck source=SCRIPTDIR/environment.sh
source "$script_path/environment.sh"

DRY_RUN="${DRY_RUN:-}"
# action.yml and main.sh check this too.
if [[ "$DRY_RUN" != "true" && "$DRY_RUN" != "false" ]]; then
  echo "::error::'dry-run' must be 'true' or 'false'."
  exit 1
fi
: "${PACK_DIR:?PACK_DIR must be set}"
: "${ROOT_YARN_VERSION:?ROOT_YARN_VERSION must be set}"

# The root's Yarn, which main.sh checked, by version through Corepack. Plain
# `yarn` would run the Yarn that this workspace's package.json names, and
# Yarn 1 runs `yarn npm publish` as the workspace's `npm` script.
yarn=(corepack "yarn@$ROOT_YARN_VERSION")

# Runs a command with workflow commands in its output turned off. Yarn prints
# the names of the packed files, which the repository controls, so a file name
# could otherwise start a line with `::`.
run_quoted() {
  local token status=0
  token="$(openssl rand -hex 16)"
  echo "::stop-commands::$token"
  "$@" || status=$?
  echo "::$token::"
  return "$status"
}

# main.sh runs this script only for a package whose name and version
# needs-publish.sh validated.
package_version="$(jq --raw-output .version package.json)"
if [[ "$package_version" == "0.0.0" ]]; then
  echo "Version is 0.0.0. Not publishing."
  exit 0
fi

package_name="$(jq --raw-output .name package.json)"

if [[ "$DRY_RUN" == "false" ]]; then
  # main.sh checks this too, before publishing anything.
  if [[ -z "${ACTIONS_ID_TOKEN_REQUEST_URL:-}" ]]; then
    echo "::error::OIDC is not available to publish $package_name. Grant the job 'id-token: write'."
    exit 1
  fi
  echo "Publishing $package_name with OIDC."
  publish_cmd=("${yarn[@]}" npm publish --tag "$PUBLISH_NPM_TAG" --staged)
  if [[ "${REPOSITORY_VISIBILITY:-}" == "public" ]]; then
    publish_cmd+=(--provenance)
  fi
  run_quoted "${publish_cmd[@]}"
  exit 0
fi

echo "Performing a dry run."
run_quoted "${yarn[@]}" pack --out "$PACK_DIR/%s-%v.tgz"

# Yarn's %s is the package name with "/" replaced by "-"; a scope's "@" stays.
tarball="$PACK_DIR/${package_name//\//-}-$package_version.tgz"
checksum="$(shasum -a 1 "$tarball" | cut -d' ' -f1)"
integrity="sha512-$(openssl dgst -sha512 -binary "$tarball" | openssl base64 -A)"

echo "Checksum: $checksum"
echo "Integrity: $integrity"

if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
  {
    echo "### $package_name"
    echo
    echo "- Checksum: \`$checksum\`"
    echo "- Integrity: \`$integrity\`"
    echo
  } >>"$GITHUB_STEP_SUMMARY"
fi
