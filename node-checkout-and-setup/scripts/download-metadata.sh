#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Downloads the repository metadata that the action needs before checkout:
# .nvmrc (to pick a Node.js version), package.json (for the package manager
# and the cache paths), the lockfile (for the lookup-only cache check) and,
# for pnpm, pnpm-workspace.yaml (for the cache paths). Files that already
# exist in the workspace are used as they are. Nothing is downloaded into a
# workspace that is already checked out (has .git): the files there belong to
# the checked-out commit, which may differ from `ref` or github.sha.
#
# Environment:
#   IS_HIGH_RISK_ENVIRONMENT, CACHE_NODE_MODULES, SKIP_INSTALL, INPUT_NODE_VERSION
#   OWNER_AND_REPO, COMMIT_HASH, REPO_VISIBILITY, GH_TOKEN
#   METADATA_DIR: where to put .nvmrc, package.json and pnpm-workspace.yaml
#   ACTION_PATH: the action's directory
#
# Outputs (to $GITHUB_OUTPUT): checked-out, nvmrc-path, package-json-path,
#   package-manager, lockfile, lockfile-available, pnpm-workspace-path,
#   pnpm-workspace-missing

set -euo pipefail

# Clear files left by an earlier call in the same job, which may have used a
# different ref.
rm -rf -- "$METADATA_DIR"
mkdir -p "$METADATA_DIR"

# Returns 0 on success, 2 if the file does not exist at the ref, and 1 on any
# other failure. Leaves no file behind on failure.
download_file() {
  local file_path="$1"
  local destination="$2"
  local status=0 http_code error_file

  if [[ -s "$destination" ]]; then
    return 0
  fi

  # Public repositories: the raw URL is served from a CDN and is not subject to
  # the REST API rate limit. Private repositories need an authenticated call.
  if [[ "$REPO_VISIBILITY" == "public" ]]; then
    http_code="$(curl -sS -o "$destination" -w '%{http_code}' \
      "https://raw.githubusercontent.com/${OWNER_AND_REPO}/${COMMIT_HASH}/${file_path}")" || status=1
    if [[ "$status" -eq 0 && "$http_code" != "200" ]]; then
      status=1
      if [[ "$http_code" == "404" ]]; then
        status=2
      fi
    fi
  else
    error_file="$(mktemp)"
    gh api "repos/${OWNER_AND_REPO}/contents/${file_path}?ref=${COMMIT_HASH}" \
      --header "Accept: application/vnd.github.raw+json" >"$destination" 2>"$error_file" || status=1
    if [[ "$status" -ne 0 ]] && grep -q 'HTTP 404' "$error_file"; then
      status=2
    elif [[ "$status" -ne 0 ]]; then
      cat "$error_file" >&2
    fi
    rm -f "$error_file"
  fi

  if [[ "$status" -ne 0 ]]; then
    rm -f "$destination"
  fi
  return "$status"
}

write_output() {
  echo "$1=$2" >>"$GITHUB_OUTPUT"
}

# The action's checkout steps use this output too, so that they and this
# script agree on whether the workspace is checked out.
checked_out="false"
if [[ -e .git ]]; then
  checked_out="true"
fi
write_output "checked-out" "$checked_out"

low_risk_cache_lookup="false"
if [[ "$IS_HIGH_RISK_ENVIRONMENT" == "false" && "$CACHE_NODE_MODULES" == "true" && "$SKIP_INSTALL" != "true" ]]; then
  low_risk_cache_lookup="true"
fi

# Metadata for the cache paths is needed only in a low-risk job that installs.
# In a checkout, only the files there are used.
download_cache_metadata="false"
if [[ "$IS_HIGH_RISK_ENVIRONMENT" == "false" && "$SKIP_INSTALL" != "true" && "$checked_out" == "false" ]]; then
  download_cache_metadata="true"
fi

# .nvmrc is required only when node-version is not given; without either, the
# Node.js version cannot be determined, so a missing .nvmrc in a checkout or a
# failed download is fatal.
nvmrc_path=""
if [[ -s .nvmrc ]]; then
  nvmrc_path=".nvmrc"
elif [[ -z "$INPUT_NODE_VERSION" && "$checked_out" == "true" ]]; then
  echo "::error::No non-empty .nvmrc in the checked-out workspace. Add one or set the node-version input."
  exit 1
elif [[ -z "$INPUT_NODE_VERSION" ]]; then
  nvmrc_path="$METADATA_DIR/.nvmrc"
  if ! download_file ".nvmrc" "$nvmrc_path"; then
    echo "::error::Either provide the node-version input or have a .nvmrc at the requested ref. Failed to download .nvmrc from ${OWNER_AND_REPO}@${COMMIT_HASH}."
    exit 1
  fi
fi
write_output "nvmrc-path" "$nvmrc_path"

# package.json gives the package manager and the workspace node_modules paths
# to cache. Without it, the package manager is taken to be Yarn and the cache
# falls back to the broad **/node_modules path. A checkout without a root
# package.json is not a project the action can install; the "Detect package
# manager" step fails there.
package_json_path=""
if [[ -s package.json ]]; then
  package_json_path="package.json"
elif [[ "$download_cache_metadata" == "true" ]]; then
  package_json_path="$METADATA_DIR/package.json"
  if ! download_file "package.json" "$package_json_path"; then
    package_json_path=""
    echo "::warning::Failed to download package.json from ${OWNER_AND_REPO}@${COMMIT_HASH}; caching **/node_modules instead."
  fi
fi
write_output "package-json-path" "$package_json_path"

detected="$("$ACTION_PATH/scripts/detect-package-manager.sh" "$package_json_path")"
read -r package_manager lockfile <<<"$detected"
write_output "package-manager" "$package_manager"
write_output "lockfile" "$lockfile"

# hashFiles() only sees the workspace, so the lockfile is downloaded into the
# workspace root. actions/checkout overwrites it later. A failed download only
# disables the lookup-only cache check. In a checkout, the action doesn't
# check out again, so nothing would replace a downloaded lockfile: its
# lockfile is used as it is, or there is none.
lockfile_available="false"
if [[ -s "$lockfile" ]]; then
  lockfile_available="true"
elif [[ "$low_risk_cache_lookup" == "true" && "$checked_out" == "false" ]]; then
  if download_file "$lockfile" "$lockfile"; then
    lockfile_available="true"
  else
    echo "::warning::Failed to download $lockfile from ${OWNER_AND_REPO}@${COMMIT_HASH}; not checking for a cache hit before setup."
  fi
fi
write_output "lockfile-available" "$lockfile_available"

# pnpm reads its workspace packages from pnpm-workspace.yaml, not package.json.
# A project without one has no workspace packages, which is different from a
# failed download: compute-cache-paths.sh falls back to a broad path only for
# the latter.
pnpm_workspace_path=""
pnpm_workspace_missing="false"
if [[ "$package_manager" == "pnpm" ]]; then
  if [[ -s pnpm-workspace.yaml ]]; then
    pnpm_workspace_path="pnpm-workspace.yaml"
  elif [[ "$checked_out" == "true" ]]; then
    pnpm_workspace_missing="true"
  elif [[ "$download_cache_metadata" == "true" ]]; then
    pnpm_workspace_path="$METADATA_DIR/pnpm-workspace.yaml"
    status=0
    download_file "pnpm-workspace.yaml" "$pnpm_workspace_path" || status=$?
    if [[ "$status" -ne 0 ]]; then
      pnpm_workspace_path=""
    fi
    if [[ "$status" -eq 2 ]]; then
      pnpm_workspace_missing="true"
    elif [[ "$status" -ne 0 ]]; then
      echo "::warning::Failed to download pnpm-workspace.yaml from ${OWNER_AND_REPO}@${COMMIT_HASH}; caching **/node_modules instead."
    fi
  fi
fi
write_output "pnpm-workspace-path" "$pnpm_workspace_path"
write_output "pnpm-workspace-missing" "$pnpm_workspace_missing"
