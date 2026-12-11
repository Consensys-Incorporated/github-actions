#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Usage: stage-publish.sh [--dry-run] <tarball>
#
# Stages the package in <tarball>, an absolute path, on npm with
# `npm stage publish`, with OIDC (npm trusted publishing): the package goes
# live only once a maintainer approves it. With provenance if
# REPOSITORY_VISIBILITY is `public`. Doesn't depend on the package manager
# that packed the tarball.
#
# With --dry-run, runs `npm stage publish --dry-run --loglevel verbose`, which
# stages nothing. npm still fetches the job's OIDC token and asks the registry
# to exchange it, and logs both requests, but doesn't sign provenance (see the
# README's Development section).
#
# Environment: NPM_CLI (the npm to run, 11.15.0 or later, as staging-npm.sh
# prints), PUBLISH_NPM_TAG, REPOSITORY_VISIBILITY, and the
# variables npm's OIDC and provenance need (ACTIONS_ID_TOKEN_REQUEST_URL,
# ACTIONS_ID_TOKEN_REQUEST_TOKEN and GitHub's default variables).
#
# npm runs in an empty environment apart from those variables, PATH and a
# private HOME, with empty user and global configuration files, in a private
# directory with a package.json of its own, so that no .npmrc applies (not
# the repository's, the user's, or one in a shared directory such as /tmp),
# and no npm_config_* or proxy variable from the caller's job either. The
# registry, and the registry of the package's scope, are set on the command
# line, which also takes precedence over the tarball's `publishConfig` (which
# npm reads as settings too; sanitize.sh rejects keys other than the ones pnpm
# uses, access and the npm registry). So are --dry-run, --provenance and
# --access, always: --access is publishConfig.access if set, otherwise
# restricted for a scoped package and public for another, as Yarn decides.
# Lifecycle scripts don't run for a tarball; --ignore-scripts says so anyway.

set -euo pipefail

dry_run=false
if [[ "${1:-}" == "--dry-run" ]]; then
  dry_run=true
  shift
fi
if (($# != 1)) || [[ "$1" != /* ]]; then
  echo "Usage: stage-publish.sh [--dry-run] <tarball>, an absolute path" >&2
  exit 2
fi
tarball="$1"
: "${NPM_CLI:?NPM_CLI must be set}"
: "${PUBLISH_NPM_TAG:?PUBLISH_NPM_TAG must be set}"

if [[ ! -f "$tarball" ]]; then
  printf '::error::No tarball at %q.\n' "$tarball"
  exit 1
fi

# The package name selects the scope's registry option. publish.sh checked it
# against the name needs-publish.sh validated; check it again here, as it
# becomes an option.
manifest="$(tar -O -xzf "$tarball" package/package.json)"
name="$(jq --raw-output '.name // ""' <<<"$manifest")"
name_pattern='^(@[A-Za-z0-9~-][A-Za-z0-9._~-]*/)?[A-Za-z0-9~-][A-Za-z0-9._~-]*$'
if [[ ! "$name" =~ $name_pattern ]]; then
  printf '::error::Invalid package name in %q: %q\n' "$tarball" "$name"
  exit 1
fi

npm_home="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/npm-publish-npm.XXXXXX")"
trap 'rm -rf -- "$npm_home"' EXIT
# npm refuses to load one file as both.
: >"$npm_home/user-npmrc"
: >"$npm_home/global-npmrc"
echo '{}' >"$npm_home/package.json"

registry=https://registry.npmjs.org/
options=(
  stage publish
  --tag "$PUBLISH_NPM_TAG"
  --registry "$registry"
  --userconfig "$npm_home/user-npmrc"
  --globalconfig "$npm_home/global-npmrc"
  --workspaces false
  --ignore-scripts
)
if [[ "$name" == @*/* ]]; then
  options+=("--${name%%/*}:registry=$registry")
fi
# sanitize.sh allows only public or restricted.
access="$(jq --raw-output '.publishConfig.access? // empty' <<<"$manifest")"
if [[ "$access" != "public" && "$access" != "restricted" ]]; then
  access=public
  if [[ "$name" == @*/* ]]; then
    access=restricted
  fi
fi
options+=(--access "$access")
provenance=false
if [[ "${REPOSITORY_VISIBILITY:-}" == "public" ]]; then
  provenance=true
fi
options+=("--provenance=$provenance" "--dry-run=$dry_run")
if [[ "$dry_run" == "true" ]]; then
  options+=(--loglevel verbose)
fi

# What npm's OIDC token exchange (lib/utils/oidc.js, with ci-info) and
# provenance (libnpmpublish/lib/provenance.js, sigstore) read.
environment=(PATH="$PATH" HOME="$npm_home")
for name_var in CI GITHUB_ACTIONS ACTIONS_ID_TOKEN_REQUEST_URL ACTIONS_ID_TOKEN_REQUEST_TOKEN \
  GITHUB_EVENT_NAME GITHUB_REF GITHUB_REPOSITORY GITHUB_REPOSITORY_ID GITHUB_REPOSITORY_OWNER_ID \
  GITHUB_RUN_ATTEMPT GITHUB_RUN_ID GITHUB_SERVER_URL GITHUB_SHA GITHUB_WORKFLOW_REF RUNNER_ENVIRONMENT; do
  if [[ -n "${!name_var+set}" ]]; then
    environment+=("$name_var=${!name_var}")
  fi
done

# `--` so that a path starting with `-` isn't read as an option. npm prints
# the package's file names, which the repository controls, so workflow
# commands are off while it runs.
cd "$npm_home"
token="$(openssl rand -hex 16)"
echo "::stop-commands::$token"
status=0
env -i "${environment[@]}" "$NPM_CLI" "${options[@]}" -- "$tarball" || status=$?
echo "::$token::"
exit "$status"
