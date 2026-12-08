#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Computes the node_modules cache paths: the root node_modules and
# <pattern>/node_modules for each workspace pattern.
#
# Yarn: also Yarn's install state. Workspace patterns come from package.json;
# without one, falls back to **/node_modules.
#
# pnpm: workspace patterns come from pnpm-workspace.yaml, whose negated
# patterns are skipped. A project without one has only the root node_modules.
# If it is not known whether there is one (a failed download), falls back to
# every node_modules directory outside another node_modules: pnpm keeps its
# packages under node_modules/.pnpm, and the root node_modules already holds
# them.
#
# Environment:
#   PACKAGE_MANAGER: yarn or pnpm
#   PACKAGE_JSON_FILE: path to package.json, or empty (Yarn)
#   PNPM_WORKSPACE_FILE: path to pnpm-workspace.yaml, or empty (pnpm)
#   PNPM_WORKSPACE_MISSING: true if the project has no pnpm-workspace.yaml (pnpm)
#
# Outputs (to $GITHUB_OUTPUT): paths (newline-separated)

set -euo pipefail

if [[ "$PACKAGE_MANAGER" == "pnpm" ]]; then
  if [[ -n "$PNPM_WORKSPACE_FILE" && -s "$PNPM_WORKSPACE_FILE" ]]; then
    paths="$(
      {
        echo "node_modules"
        yq -r '.packages // [] | .[] | select(test("^!") | not) | . + "/node_modules"' "$PNPM_WORKSPACE_FILE"
      } | awk 'NF && !seen[$0]++'
    )"
  elif [[ "$PNPM_WORKSPACE_MISSING" == "true" ]]; then
    paths="node_modules"
  else
    paths="$(printf '%s\n' "**/node_modules" "!**/node_modules/**/node_modules")"
  fi
elif [[ -n "$PACKAGE_JSON_FILE" && -s "$PACKAGE_JSON_FILE" ]]; then
  paths="$(
    {
      echo ".yarn/install-state.gz"
      echo "node_modules"
      jq -r '
        (.workspaces // [])
        | if type == "array" then .
          elif type == "object" then (.packages // [])
          elif type == "string" then [.]
          else []
          end
        | .[]
        | "\(.)/node_modules"
      ' "$PACKAGE_JSON_FILE"
    } | awk 'NF && !seen[$0]++'
  )"
else
  paths="$(printf '%s\n' ".yarn/install-state.gz" "**/node_modules")"
fi

delimiter="EOF_$(openssl rand -hex 16)"
{
  echo "paths<<$delimiter"
  echo "$paths"
  echo "$delimiter"
} >>"$GITHUB_OUTPUT"
