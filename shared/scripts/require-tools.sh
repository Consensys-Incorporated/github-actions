#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Fails, with an ::error:: on stderr, unless this is bash 5 or later and jq
# on PATH is 1.7 or later. Older versions, such as macOS's /bin/bash 3.2 or
# ubuntu-22.04's jq 1.6, are not supported. Sourced first by the scripts that
# need them, so that they fail with this message rather than partway
# through; it must itself run in any bash.
#
# Usage: source require-tools.sh <name of the caller, for the message>

# bash_version_supported <major version>
bash_version_supported() {
  (($1 >= 5))
}

# jq_version_supported <output of jq --version>
jq_version_supported() {
  [[ "$1" =~ ^jq-([0-9]+)\.([0-9]+) ]] &&
    ((BASH_REMATCH[1] > 1 || (BASH_REMATCH[1] == 1 && BASH_REMATCH[2] >= 7)))
}

if ! bash_version_supported "${BASH_VERSINFO[0]}"; then
  echo "::error::$1 needs bash 5 or later; this is bash $BASH_VERSION. On macOS, install a newer bash and put it first on PATH." >&2
  exit 1
fi

if ! command -v jq >/dev/null; then
  echo "::error::$1 needs jq 1.7 or later, which is not installed." >&2
  exit 1
fi
_jq_version="$(jq --version 2>/dev/null || true)"
if ! jq_version_supported "$_jq_version"; then
  echo "::error::$1 needs jq 1.7 or later; jq on PATH is '${_jq_version//[^A-Za-z0-9._-]/}'. Use a runner image with jq 1.7 or later, such as ubuntu-24.04, or install it first." >&2
  exit 1
fi
unset _jq_version
