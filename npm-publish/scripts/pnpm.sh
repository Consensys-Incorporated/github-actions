#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Sourced by main.sh and publish.sh for pnpm projects.
#
# pnpm reads settings from the user's home directory (`~/.npmrc`, its global
# `config.yaml`) and from the environment, in variable names that bash can't
# always unset (`npm_config_@scope:registry`). So pnpm runs with an empty
# environment, apart from what it and Corepack need, and with a new, empty
# home directory: not the job's `PNPM_CONFIG_*`, `npm_config_*` or
# `NODE_OPTIONS`. Corepack keeps its cache, its `COREPACK_*` variables and the
# job's proxy variables, so that it finds or downloads the same pnpm.

# The lowest pnpm versions this action supports, by major version. The action
# runs `pnpm pack --ignore-scripts --ignore-pnpmfile --json` in a checkout
# without node_modules (the publish job doesn't install):
#
# - pnpm 11 accepts --ignore-scripts and --ignore-pnpmfile on `pack` since
#   11.28.13 ("`pnpm pack` now accepts `--ignore-pnpmfile` and
#   `--ignore-scripts`", https://github.com/pnpm/pnpm/releases/tag/v11.28.13,
#   pnpm/pnpm#18132); earlier, it fails with "Unknown options".
# - pnpm 12, a rewrite, accepts them on `pack` since 12.4.0 (not in the
#   release notes; checked: 12.3.0 rejects them), and resolves `workspace:`
#   ranges without node_modules since 12.7.0 ("now resolves `workspace:`
#   dependencies from workspace manifests when `node_modules` is not
#   installed", https://github.com/pnpm/pnpm/releases/tag/v12.7.0,
#   pnpm/pnpm#6567); before, `pnpm pack` fails with
#   ERR_PNPM_CANNOT_RESOLVE_WORKSPACE_PROTOCOL.
#
# `pack --json` dates from 9.14.1, and `--config.pm-on-fail=ignore` is ignored
# by a pnpm that doesn't know the setting.
# shellcheck disable=SC2034 # Used by the scripts that source this file.
readonly PNPM_MINIMUM_VERSIONS="11.28.13 or later 11.x, or 12.7.0 or later"

# pnpm_version_supported <version>: succeeds if <version> (MAJOR.MINOR.PATCH,
# with an optional prerelease suffix and +<hash>) is a supported pnpm version.
# A prerelease of a minimum version precedes it, so is not supported.
pnpm_version_supported() {
  local major minor patch prerelease=false
  IFS='.' read -r major minor patch <<<"${1%%+*}"
  if [[ "$patch" == *[!0-9]* ]]; then
    prerelease=true
  fi
  patch="${patch%%[!0-9]*}"
  [[ "$major" =~ ^[0-9]+$ && "$minor" =~ ^[0-9]+$ && "$patch" =~ ^[0-9]+$ ]] || return 1
  if [[ "$prerelease" == "true" ]] && [[ "$major.$minor.$patch" == "11.28.13" || "$major.$minor.$patch" == "12.7.0" ]]; then
    return 1
  fi
  if ((major == 11)); then
    ((minor > 28 || (minor == 28 && patch >= 13)))
  else
    ((major > 12 || (major == 12 && minor >= 7)))
  fi
}

# root_pnpm_version: prints the pnpm version that the root package.json's
# `packageManager` field names, as main.sh checked it with
# detect-package-manager.sh, with its +<hash> if that is one Corepack checks
# the pnpm it downloads against (+sha<bits>.<hex>); other build metadata is
# dropped, as Corepack would read it as a hash algorithm. Read from the file,
# not with `pnpm --version`: pnpm 11 loads the repository's .pnpmfile.cjs for
# that, even with --ignore-pnpmfile.
root_pnpm_version() {
  local spec version
  spec="$(jq --raw-output '.packageManager' package.json)"
  version="${spec#pnpm@}"
  if [[ "$version" == *+* && ! "${version#*+}" =~ ^sha(1|224|256|384|512)\.[0-9a-f]+$ ]]; then
    version="${version%%+*}"
  fi
  echo "$version"
}

# run_pnpm <args...>: runs `corepack pnpm@$ROOT_PNPM_VERSION <args>` in the
# current directory, in the environment described above. ROOT_PNPM_VERSION
# may end in +<hash>.
run_pnpm() {
  : "${ROOT_PNPM_VERSION:?ROOT_PNPM_VERSION must be set}"
  local home name status=0
  # Corepack's default cache, before HOME changes.
  local corepack_home="${COREPACK_HOME:-${XDG_CACHE_HOME:-$HOME/.cache}/node/corepack}"
  home="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/npm-publish-pnpm-home.XXXXXX")"
  local -a environment=(
    PATH="$PATH"
    HOME="$home"
    XDG_CONFIG_HOME="$home/.config"
    XDG_DATA_HOME="$home/.local/share"
    XDG_STATE_HOME="$home/.local/state"
    XDG_CACHE_HOME="$home/.cache"
    COREPACK_HOME="$corepack_home"
    COREPACK_ENV_FILE=0
    COREPACK_ENABLE_DOWNLOAD_PROMPT=0
  )
  for name in $(compgen -e); do
    case "$name" in
      COREPACK_HOME | COREPACK_ENV_FILE | COREPACK_ENABLE_DOWNLOAD_PROMPT) ;;
      COREPACK_* | CI | TMPDIR | LANG | LC_ALL | NODE_EXTRA_CA_CERTS | SSL_CERT_FILE | SSL_CERT_DIR | \
        HTTP_PROXY | HTTPS_PROXY | ALL_PROXY | NO_PROXY | http_proxy | https_proxy | all_proxy | no_proxy)
        environment+=("$name=${!name}")
        ;;
    esac
  done
  env -i "${environment[@]}" corepack "pnpm@$ROOT_PNPM_VERSION" "$@" || status=$?
  rm -rf -- "$home"
  return "$status"
}
