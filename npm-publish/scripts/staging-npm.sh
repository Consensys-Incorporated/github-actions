#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Usage: staging-npm.sh
#
# Prints the path of an npm that can run `npm stage publish`: npm 11.15.0 or
# later (https://docs.npmjs.com/cli/v11/commands/npm-stage). That is the npm
# on PATH if it is new enough, as with Node.js 24.18.0 and later. Otherwise
# installs the npm pinned in the action's npm-cli/package-lock.json, at its
# integrity hash, into $STAGING_NPM_DIR (default: $RUNNER_TEMP/npm-publish-npm),
# a new directory, and prints that one's path. Fails if neither is new enough.
#
# Nothing from the repository runs. Like the other npm commands the action
# runs, npm runs with an empty environment apart from PATH and a private HOME,
# with empty user and global configuration files and the npm registry on the
# command line, in a directory with nothing but the action's files.

set -euo pipefail

readonly MINIMUM_VERSION=11.15.0

script_path="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
lock_dir="$script_path/../npm-cli"

# version_at_least <version> <minimum>: compares MAJOR.MINOR.PATCH. A
# prerelease of <minimum> precedes it, so is older.
version_at_least() {
  local major minor patch min_major min_minor min_patch prerelease=false
  IFS='.' read -r major minor patch <<<"$1"
  IFS='.' read -r min_major min_minor min_patch <<<"$2"
  if [[ "$patch" =~ ^[0-9]+- ]]; then
    prerelease=true
  fi
  patch="${patch%%[!0-9]*}"
  [[ "$major" =~ ^[0-9]+$ && "$minor" =~ ^[0-9]+$ && "$patch" =~ ^[0-9]+$ ]] || return 1
  if [[ "$prerelease" == "true" && "$major.$minor.$patch" == "$2" ]]; then
    return 1
  fi
  ((major > min_major || (major == min_major && (minor > min_minor || (minor == min_minor && patch >= min_patch)))))
}

work="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/npm-publish-npm-version.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT
: >"$work/user-npmrc"
: >"$work/global-npmrc"
echo '{}' >"$work/package.json"

# isolated_npm <directory> <npm> <args...>: runs <npm> <args> in <directory>,
# in the environment described above.
isolated_npm() {
  local dir="$1" npm="$2"
  shift 2
  (cd "$dir" && env -i PATH="$PATH" HOME="$work" "$npm" "$@" \
    --userconfig "$work/user-npmrc" --globalconfig "$work/global-npmrc")
}

if ! npm_path="$(command -v npm)"; then
  echo "::error::npm is not installed." >&2
  exit 1
fi
version="$(isolated_npm "$work" "$npm_path" --version)"
if version_at_least "$version" "$MINIMUM_VERSION"; then
  echo "npm $version (at $npm_path) can stage packages." >&2
  echo "$npm_path"
  exit 0
fi

pinned="$(jq --raw-output '.packages["node_modules/npm"].version' "$lock_dir/package-lock.json")"
echo "npm $version (at $npm_path) is older than $MINIMUM_VERSION, which \`npm stage publish\` needs. Installing npm $pinned." >&2

target="${STAGING_NPM_DIR:-${RUNNER_TEMP:-${TMPDIR:-/tmp}}/npm-publish-npm}"
rm -rf -- "$target"
mkdir -p "$target"
cp "$lock_dir/package.json" "$lock_dir/package-lock.json" "$target/"
# `npm ci` installs exactly the lockfile's packages, checking their integrity
# hashes, without install scripts. Its output goes to stderr: stdout is the
# path.
isolated_npm "$target" "$npm_path" ci --ignore-scripts --no-audit --no-fund --registry https://registry.npmjs.org >&2

installed="$target/node_modules/.bin/npm"
version="$(isolated_npm "$work" "$installed" --version 2>/dev/null || true)"
if ! version_at_least "$version" "$MINIMUM_VERSION"; then
  printf '::error::npm %s or later is required to stage packages, and the installed npm reports version %q.\n' "$MINIMUM_VERSION" "$version" >&2
  exit 1
fi
echo "npm $version (at $installed) can stage packages." >&2
echo "$installed"
