#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Sourced by every script that runs Yarn or pnpm, with PACKAGE_MANAGER set to
# what detect-package-manager.sh printed.
#
# `YARN_*` environment variables override the configuration file the action
# controls (e.g. YARN_NPM_PUBLISH_REGISTRY), and the caller's job may set them.
# Yarn matches their names case-insensitively, so `yarn_rc_filename` would
# load the repository's `.yarnrc.yml`. Unset all of them, in any case, except
# the exact names the action itself sets or needs.
#
# For pnpm, also unset `PNPM_CONFIG_*` and `npm_config_*`, in any case: pnpm
# reads its settings from the first (e.g. PNPM_CONFIG_REGISTRY,
# pnpm_config_pnpmfile), and pnpm before 11 from the second. (So Corepack
# doesn't see npm_config_proxy or npm_config_https_proxy either; HTTPS_PROXY
# still applies.) Not for Yarn, which reads neither, but whose Corepack
# download may rely on npm_config_https_proxy. The npm commands the action
# runs get an empty environment of their own (see npm-view.sh and
# stage-publish.sh).
#
# `yarn` and `pnpm` are Corepack's shims, and Corepack reads `COREPACK_*`
# variables from a `.corepack.env` file in the repository as well as from the
# environment. In that file, COREPACK_ENABLE_UNSAFE_CUSTOM_URLS=1 would let the
# `packageManager` field be any URL. Set COREPACK_ENV_FILE=0 so that Corepack
# doesn't read the file. COREPACK_* variables set by the caller's job, such as
# a mirror's COREPACK_NPM_REGISTRY, are left alone.

for name in $(compgen -e | grep -i '^yarn_' || true); do
  case "$name" in
    YARN_RC_FILENAME | YARN_IGNORE_PATH) ;;
    *) unset "$name" ;;
  esac
done

case "${PACKAGE_MANAGER:?PACKAGE_MANAGER must be set}" in
  yarn) ;;
  pnpm)
    for name in $(compgen -e | grep -iE '^(pnpm|npm)_config_' || true); do
      unset "$name"
    done
    ;;
  *)
    printf '::error::Unsupported package manager: %q\n' "$PACKAGE_MANAGER"
    exit 1
    ;;
esac

export COREPACK_ENV_FILE=0
