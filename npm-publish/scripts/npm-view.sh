#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Usage: npm-view.sh <spec> [versions]
#
# Prints the version npm reports for <spec>: the latest version for a package
# name, or the version itself for <name>@<version>. With `versions`, prints
# every version of the package <spec> names instead, one per line. Prints
# nothing if npm has no match (E404). Fails on any other error, so that a
# registry outage or rate limit can't read as "not on npm".

set -euo pipefail

spec="$1"
field="${2:-version}"
if [[ "$field" != "version" && "$field" != "versions" ]]; then
  echo "npm-view.sh: unknown field: $field" >&2
  exit 1
fi

# The registry is set on the command line, which takes precedence over any
# configuration file. A scope's registry is a separate setting, which
# --registry doesn't override.
registry=https://registry.npmjs.org
options=(--registry "$registry")
if [[ "$spec" == @*/* ]]; then
  options+=("--${spec%%/*}:registry=$registry")
fi

# --registry pins only the URL: a proxy (HTTPS_PROXY, https_proxy,
# npm_config_https_proxy, ...) still carries the request, and npm reports a
# proxy's answers as the registry's, so a proxy could make the action skip a
# version that isn't on npm, or fail a release as never published. So npm runs
# with nothing from the environment but PATH, and with empty user and global
# configuration files. A runner that can reach the registry only through a
# proxy then fails the lookup, which fails the action.
npm_home="$(mktemp -d "${TMPDIR:-/tmp}/npm-publish-view.XXXXXX")"
trap 'rm -rf -- "$npm_home"' EXIT
# npm refuses to load one file as both.
: >"$npm_home/user-npmrc"
: >"$npm_home/global-npmrc"
options+=(--userconfig "$npm_home/user-npmrc" --globalconfig "$npm_home/global-npmrc")

# npm loads the .npmrc next to the nearest package.json above its working
# directory as project configuration, which takes precedence over the user and
# global files. So npm runs in this private directory, with an empty
# package.json of its own: not in the repository, and not in a shared
# directory such as /tmp, where anyone could put a package.json and an .npmrc
# that sets a proxy. Corepack doesn't detect Yarn here either. `--` so that a
# spec starting with `-` isn't read as an option.
echo '{}' >"$npm_home/package.json"
set +e
output="$(cd "$npm_home" && env -i PATH="$PATH" HOME="$npm_home" npm view "${options[@]}" --workspaces false --json -- "$spec" "$field" 2>"$npm_home/stderr")"
status=$?
set -e

if ((status == 0)); then
  if [[ "$field" == "versions" ]]; then
    jq --raw-output 'if type == "array" then .[] else . end // empty' <<<"$output"
  else
    jq --raw-output 'if type == "array" then .[-1] else . end // empty' <<<"$output"
  fi
  exit 0
fi

if [[ "$(jq --raw-output '.error.code? // empty' <<<"$output" 2>/dev/null)" == "E404" ]]; then
  exit 0
fi

echo "::error::'npm view $spec' failed with exit code $status: $output" >&2
cat "$npm_home/stderr" >&2
exit 1
