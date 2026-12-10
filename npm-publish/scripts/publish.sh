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
# Yarn packs and publishes itself (`yarn pack`, `yarn npm publish --staged`).
# pnpm only packs (`pnpm pack`, which turns `workspace:` and `catalog:` ranges
# into versions), and npm publishes the tarball (`npm stage publish`, in
# stage-publish.sh).
#
# Environment: PACKAGE_MANAGER, PUBLISH_NPM_TAG, DRY_RUN,
# ACTIONS_ID_TOKEN_REQUEST_URL, REPOSITORY_VISIBILITY, PACK_DIR (where to
# write tarballs), GITHUB_STEP_SUMMARY; ROOT_YARN_VERSION for Yarn;
# ROOT_PNPM_VERSION, and NPM_CLI with DRY_RUN=false, for pnpm.

set -euo pipefail

script_path="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

PACKAGE_MANAGER="${PACKAGE_MANAGER:-yarn}"

# shellcheck source=SCRIPTDIR/environment.sh
source "$script_path/environment.sh"

DRY_RUN="${DRY_RUN:-}"
# action.yml and main.sh check this too.
if [[ "$DRY_RUN" != "true" && "$DRY_RUN" != "false" ]]; then
  echo "::error::'dry-run' must be 'true' or 'false'."
  exit 1
fi
: "${PACK_DIR:?PACK_DIR must be set}"

case "$PACKAGE_MANAGER" in
  yarn)
    : "${ROOT_YARN_VERSION:?ROOT_YARN_VERSION must be set}"
    # The root's Yarn, which main.sh checked, by version through Corepack.
    # Plain `yarn` would run the Yarn that this workspace's package.json
    # names, and Yarn 1 runs `yarn npm publish` as the workspace's `npm`
    # script.
    yarn=(corepack "yarn@$ROOT_YARN_VERSION")
    ;;
  pnpm)
    : "${ROOT_PNPM_VERSION:?ROOT_PNPM_VERSION must be set}"
    # shellcheck source=SCRIPTDIR/pnpm.sh
    source "$script_path/pnpm.sh"
    ;;
  *)
    printf '::error::Unsupported package manager: %q\n' "$PACKAGE_MANAGER"
    exit 1
    ;;
esac

# Runs a command with workflow commands in its output turned off. Yarn and
# pnpm print the names of the packed files, which the repository controls, so
# a file name could otherwise start a line with `::`.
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

# pnpm_pack_to <json file> <directory>: packs the package into <directory>
# with the root's pnpm, without its lifecycle scripts or pnpmfile, and writes
# pnpm's JSON report to <json file>. pm-on-fail=ignore: pnpm doesn't look up,
# download or switch to another pnpm version, as `packageManager` or
# `devEngines.packageManager` could make it.
pnpm_pack_to() {
  run_pnpm pack --ignore-scripts --ignore-pnpmfile --json --config.pm-on-fail=ignore \
    --pack-destination "$2" | tee "$1"
}

# pnpm_pack <directory>: packs the package into <directory>, a new empty
# directory, and prints the tarball's path. Fails unless the tarball's
# package.json has the name and version that main.sh checked, and no
# `workspace:` or `catalog:` range left. Run in a command substitution, where
# bash turns set -e off, so failures return explicitly.
pnpm_pack() {
  local dir="$1" report tarball manifest problem
  report="$(mktemp "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/npm-publish-pack.XXXXXX")" || return 1
  run_quoted pnpm_pack_to "$report" "$dir" >&2 || return 1
  # The tarball's name comes from pnpm, which names `@scope/a`
  # scope-a-<version>.tgz.
  tarball="$(jq --raw-output 'if type == "object" and (.filename | type) == "string" then .filename else error("unexpected pnpm pack --json output") end' "$report")" || return 1
  rm -f -- "$report"
  tarball="$dir/$(basename -- "$tarball")"
  if [[ ! -f "$tarball" || "$(find "$dir" -maxdepth 1 -name '*.tgz' | wc -l)" -ne 1 ]]; then
    echo "::error::pnpm pack did not write exactly one tarball for $package_name." >&2
    return 1
  fi
  manifest="$(tar -O -xzf "$tarball" package/package.json)" || return 1
  problem="$(jq --raw-output --arg name "$package_name" --arg version "$package_version" '
    if .name != $name or .version != $version then
      "The packed package.json has name \(.name | tojson) and version \(.version | tojson), not \($name)@\($version)."
    else
      [(.dependencies, .devDependencies, .peerDependencies, .optionalDependencies) // {} | to_entries[]
        | select(.value | type == "string" and test("^(workspace|catalog):")) | .key] |
      if length > 0 then "The packed package.json of \($name) has workspace: or catalog: ranges left for: \(tojson)." else empty end
    end
  ' <<<"$manifest")" || return 1
  if [[ -n "$problem" ]]; then
    echo "::error::$problem" >&2
    return 1
  fi
  echo "$tarball"
}

if [[ "$DRY_RUN" == "false" ]]; then
  # main.sh checks this too, before publishing anything.
  if [[ -z "${ACTIONS_ID_TOKEN_REQUEST_URL:-}" ]]; then
    echo "::error::OIDC is not available to publish $package_name. Grant the job 'id-token: write'."
    exit 1
  fi
  echo "Publishing $package_name with OIDC."
  case "$PACKAGE_MANAGER" in
    yarn)
      publish_cmd=("${yarn[@]}" npm publish --tag "$PUBLISH_NPM_TAG" --staged)
      if [[ "${REPOSITORY_VISIBILITY:-}" == "public" ]]; then
        publish_cmd+=(--provenance)
      fi
      run_quoted "${publish_cmd[@]}"
      ;;
    pnpm)
      # Packed into a new private directory, not PACK_DIR: main.sh reports a
      # tarball there as a dry run.
      publish_dir="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/npm-publish-stage.XXXXXX")"
      tarball="$(pnpm_pack "$publish_dir")"
      # stage-publish.sh turns workflow commands off around npm itself.
      "$script_path/stage-publish.sh" "$tarball"
      rm -rf -- "$publish_dir"
      ;;
  esac
  exit 0
fi

echo "Performing a dry run."
case "$PACKAGE_MANAGER" in
  yarn)
    run_quoted "${yarn[@]}" pack --out "$PACK_DIR/%s-%v.tgz"
    # Yarn's %s is the package name with "/" replaced by "-"; a scope's "@"
    # stays.
    tarball="$PACK_DIR/${package_name//\//-}-$package_version.tgz"
    ;;
  pnpm)
    # pnpm_pack checks that PACK_DIR holds only this tarball, so pack into a
    # new directory first.
    pack_dir="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/npm-publish-pack.XXXXXX")"
    tarball="$(pnpm_pack "$pack_dir")"
    # pnpm names both @scope/a and scope-a scope-a-<version>.tgz.
    if [[ -e "$PACK_DIR/$(basename -- "$tarball")" ]]; then
      echo "::error::$PACK_DIR already has a tarball named like $package_name's: another package's. Packages whose names differ only by an @ or a / can't be packed together."
      exit 1
    fi
    mv -- "$tarball" "$PACK_DIR/"
    tarball="$PACK_DIR/$(basename -- "$tarball")"
    rm -rf -- "$pack_dir"
    ;;
esac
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
