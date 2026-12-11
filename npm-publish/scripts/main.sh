#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Publishes (or packs) every public workspace whose current version is not on
# npm yet. Run after sanitize.sh.
#
# Before publishing or packing anything, fails if any of those packages has
# never been published: OIDC can publish only a package that is already on
# npm, with its trusted publisher configured. With DRY_RUN=false, also fails
# if OIDC isn't available.
#
# The package manager is read from `packageManager` in the root package.json
# (detect-package-manager.sh): Yarn or pnpm.
#
# Environment: PUBLISH_NPM_TAG, DRY_RUN, ACTIONS_ID_TOKEN_REQUEST_URL,
# REPOSITORY_VISIBILITY, PACK_DIR; for Yarn, YARN_IGNORE_PATH and
# YARN_RC_FILENAME (the configuration file written by sanitize.sh); for pnpm,
# SANITIZED_PACKAGE_MANAGER (sanitize.sh's package-manager output).
#
# Outputs (to $GITHUB_OUTPUT): dry-run=true if any package was packed rather
# than published.

set -euo pipefail

script_path="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
shared_scripts="$script_path/../../shared/scripts"

# Tarballs go here, not /tmp, so that only this run's packages are reported
# and uploaded.
export PACK_DIR="${PACK_DIR:-${RUNNER_TEMP:-/tmp}/npm-publish-packages}"
rm -rf -- "$PACK_DIR"
mkdir -p "$PACK_DIR"

detected="$("$shared_scripts/detect-package-manager.sh" package.json)"
read -r PACKAGE_MANAGER _ <<<"$detected"
export PACKAGE_MANAGER

# shellcheck source=SCRIPTDIR/environment.sh
source "$script_path/environment.sh"

case "$PACKAGE_MANAGER" in
  yarn)
    # Without it, Yarn would load the repository's own .yarnrc.yml.
    if [[ -z "${YARN_RC_FILENAME:-}" ]]; then
      echo "::error::YARN_RC_FILENAME not set. Run sanitize.sh first."
      exit 1
    fi

    yarn_version="$(yarn --version)"
    IFS='.' read -r yarn_major yarn_minor _ <<<"$yarn_version"
    if [[ ! "$yarn_major" =~ ^[0-9]+$ || ! "$yarn_minor" =~ ^[0-9]+$ ]] ||
      ((yarn_major < 4 || (yarn_major == 4 && yarn_minor < 16))); then
      echo "::error::Yarn 4.16.0 or higher is required. Detected version: $yarn_version."
      exit 1
    fi

    # publish.sh runs this Yarn, the root's, in every workspace. `yarn` there
    # would be the Yarn that the workspace's nearest package.json names:
    # Corepack resolves it per directory. Not YARN_*: environment.sh unsets
    # those.
    export ROOT_YARN_VERSION="$yarn_version"
    ;;
  pnpm)
    # sanitize.sh removed the repository's .npmrc and pnpm settings.
    if [[ "${SANITIZED_PACKAGE_MANAGER:-}" != "pnpm" ]]; then
      echo "::error::SANITIZED_PACKAGE_MANAGER is not 'pnpm'. Run sanitize.sh first."
      exit 1
    fi

    # shellcheck source=SCRIPTDIR/pnpm.sh
    source "$script_path/pnpm.sh"
    # publish.sh runs this pnpm, the root's, as `corepack pnpm@<version>` in
    # every package.
    ROOT_PNPM_VERSION="$(root_pnpm_version)"
    if ! pnpm_version_supported "$ROOT_PNPM_VERSION"; then
      echo "::error::pnpm $PNPM_MINIMUM_VERSION or later is required. packageManager names pnpm $ROOT_PNPM_VERSION."
      exit 1
    fi
    export ROOT_PNPM_VERSION

    # stage-publish.sh stages with the npm on PATH: `npm stage publish` needs
    # npm 11.15.0 or later. Checked for dry runs too, so that the dry-run job
    # fails before the publish job's approval. Like stage-publish.sh, npm runs
    # in an empty environment apart from PATH and a private HOME, with empty
    # configuration files, in a private directory. A prerelease of 11.15.0
    # precedes it, so is too old.
    npm_dir="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/npm-publish-npm-version.XXXXXX")"
    : >"$npm_dir/user-npmrc"
    : >"$npm_dir/global-npmrc"
    echo '{}' >"$npm_dir/package.json"
    npm_version="$(cd "$npm_dir" && env -i PATH="$PATH" HOME="$npm_dir" npm --version \
      --userconfig "$npm_dir/user-npmrc" --globalconfig "$npm_dir/global-npmrc" 2>/dev/null)" || npm_version=""
    rm -rf -- "$npm_dir"
    IFS='.' read -r npm_major npm_minor npm_patch <<<"$npm_version"
    if [[ ! "$npm_major" =~ ^[0-9]+$ || ! "$npm_minor" =~ ^[0-9]+$ || ! "$npm_patch" =~ ^[0-9]+ ]] ||
      ((npm_major < 11 || (npm_major == 11 && npm_minor < 15))) ||
      [[ "$npm_major.$npm_minor.$npm_patch" == 11.15.0?* ]]; then
      echo "::error::npm 11.15.0 or later is required to stage pnpm packages. Detected version: ${npm_version:-none (npm not found or failed)}. Use Node.js 24.18.0 or later 24.x, or 26.3.0 or later, which bundle it."
      exit 1
    fi
    ;;
esac

if [[ -z "${PUBLISH_NPM_TAG:-}" ]]; then
  echo "::error::'npm-tag' not set."
  exit 1
fi

# action.yml checks this too, before anything runs.
if [[ "${DRY_RUN:-}" != "true" && "${DRY_RUN:-}" != "false" ]]; then
  echo "::error::'dry-run' must be 'true' or 'false'."
  exit 1
fi

# Usage: check_pending <names>, one per line, as needs-publish.sh printed them.
#
# Fails, listing every such package, if any of them has never been published,
# so that a release with a new package publishes nothing rather than part of
# the release. Then, with DRY_RUN=false, fails if OIDC isn't available.
check_pending() {
  local new
  new="$(
    tr '\n' '\0' <<<"$1" |
      xargs -0 -P 10 -n 1 "$script_path/never-published.sh" | LC_ALL=C sort
  )"
  if [[ -n "$new" ]]; then
    local name
    while IFS= read -r name; do
      echo "::error::$name has never been published to npm (or is restricted, which reads the same), so it can't be published with OIDC."
    done <<<"$new"
    echo "::error::Nothing was published or packed. Publish a placeholder version of each package above and configure its trusted publisher on npm, then run the release again. See https://github.com/Consensys-Incorporated/github-actions/blob/main/npm-publish/README.md#new-packages."
    exit 1
  fi

  if [[ "$DRY_RUN" == "false" && -z "${ACTIONS_ID_TOKEN_REQUEST_URL:-}" ]]; then
    echo "::error::OIDC is not available. Grant the job 'id-token: write'."
    exit 1
  fi
}

# Usage: list_public_workspaces
#
# Prints the location of each public workspace, root included, one per line,
# in the order the package manager lists them. Run in a command substitution,
# where bash turns set -e off, so failures return explicitly.
list_public_workspaces() {
  local locations location private
  case "$PACKAGE_MANAGER" in
    yarn)
      yarn workspaces list --json --no-private |
        jq --raw-output '
          .location |
          if test("[[:cntrl:]]") then
            "::error::A workspace location contains a control character.\n" | halt_error(1)
          else . end
        '
      ;;
    pnpm)
      # The packages npm-publish-release tags. workspaces.sh fails on a
      # location with a control character.
      locations="$("$shared_scripts/workspaces.sh" list pnpm .)" || return 1
      while IFS= read -r location; do
        private="$(jq '.private == true' "$location/package.json")" || return 1
        if [[ "$private" == "false" ]]; then
          echo "$location"
        fi
      done <<<"$locations"
      ;;
  esac
}

publish_monorepo() {
  echo "Workspaces detected. Treating as a monorepo."

  # One line per public workspace, in the order the package manager lists
  # them: location, name and version, tab-separated.
  local workspaces locations
  locations="$(list_public_workspaces)"
  workspaces="$(
    while IFS= read -r location; do
      [[ -n "$location" ]] || continue
      jq --raw-output --arg location "$location" '
        [
          $location,
          (.name // error("Missing .name in " + $location + "/package.json")),
          (.version // error("Missing .version in " + $location + "/package.json"))
        ] | @tsv
      ' "$location/package.json" || exit 1
    done <<<"$locations"
  )"

  # Determine up front which workspaces need publishing. Workspaces are
  # checked in parallel. Names and versions are passed NUL-separated, so that
  # xargs doesn't split them on spaces or quotes.
  local pending
  pending="$(
    while IFS=$'\t' read -r _location name version; do
      if [[ -n "$name" ]]; then
        printf '%s\0%s\0' "$name" "$version"
      fi
    done <<<"$workspaces" |
      xargs -0 -P 10 -n 2 "$script_path/needs-publish.sh"
  )"

  if [[ -z "$pending" ]]; then
    echo "No packages need publishing."
    return 0
  fi

  check_pending "$pending"

  local -a names
  mapfile -t names <<<"$pending"
  echo "Publishing ${#names[@]} package(s): ${pending//$'\n'/, }."

  # publish.sh runs in each workspace in the order the package manager lists
  # them, and the first failure stops the rest. Not through
  # `yarn workspaces foreach exec` or `pnpm -r exec`: those put the bins of
  # the workspace and its dependencies first on PATH, so a package declaring
  # a `bash`, `jq`, `npm` or `yarn` bin would run in place of the real one,
  # with OIDC in its environment.
  local location name _version
  while IFS=$'\t' read -r -u 3 location name _version; do
    if [[ -n "$name" ]] && grep -qxF -- "$name" <<<"$pending"; then
      echo "Publishing $name from $location."
      (cd -- "$location" && "$script_path/publish.sh")
    fi
  done 3<<<"$workspaces"
}

publish_polyrepo() {
  echo "No workspaces detected. Treating as a polyrepo."

  if [[ "$(jq '.private' package.json)" == "true" ]]; then
    echo "The package is private. Not publishing."
    return 0
  fi

  local manifest name version pending
  # Separate assignments, so that set -e applies to each.
  manifest="$(jq --raw-output '[.name // "", .version // ""] | @tsv' package.json)"
  IFS=$'\t' read -r name version <<<"$manifest"
  pending="$("$script_path/needs-publish.sh" "$name" "$version")"
  if [[ -z "$pending" ]]; then
    echo "No packages need publishing."
    return 0
  fi

  check_pending "$pending"

  "$script_path/publish.sh"
}

# Yarn: a monorepo has a `workspaces` field. pnpm: pnpm-workspace.yaml lists
# packages other than the root (workspaces.sh).
case "$PACKAGE_MANAGER" in
  yarn) mode="$(jq --raw-output 'if has("workspaces") then "monorepo" else "single" end' package.json)" ;;
  pnpm) mode="$("$shared_scripts/workspaces.sh" mode pnpm .)" ;;
esac
if [[ "$mode" == "monorepo" ]]; then
  publish_monorepo
else
  publish_polyrepo
fi

if compgen -G "$PACK_DIR/*.tgz" >/dev/null; then
  dry_run=true
else
  dry_run=false
fi
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  echo "dry-run=$dry_run" >>"$GITHUB_OUTPUT"
fi
