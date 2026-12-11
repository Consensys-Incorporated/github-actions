#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Computes the node_modules cache paths: the root node_modules and
# <pattern>/node_modules for each workspace pattern.
#
# Yarn: also Yarn's install state. Workspace patterns come from package.json.
#
# pnpm: workspace patterns come from pnpm-workspace.yaml (read with yq), whose
# negated patterns are skipped. A project without one has only the root
# node_modules.
#
# When pnpm's patterns are not known (a failed pnpm-workspace.yaml download),
# falls back to every node_modules directory outside another node_modules. A
# cached node_modules directory already holds the ones inside it, such as
# pnpm's packages under node_modules/.pnpm.
#
# Environment:
#   PACKAGE_MANAGER: yarn or pnpm
#   PACKAGE_JSON_FILE: path to package.json (Yarn)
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
elif [[ "$PACKAGE_MANAGER" == "yarn" ]]; then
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
  echo "::error::Unsupported package manager: '$PACKAGE_MANAGER'." >&2
  exit 1
fi

delimiter="EOF_$(openssl rand -hex 16)"
{
  echo "paths<<$delimiter"
  echo "$paths"
  echo "$delimiter"
} >>"$GITHUB_OUTPUT"
