#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Usage: configure-trusted-publisher.sh --workflow <file> --environment <name>
#          <package directory>...
#
# Configures each package's trusted publisher on npm: GitHub Actions, the
# repository in the package's `repository.url`, the workflow file <file> (the
# calling workflow's file name, such as release.yml, not a reusable
# workflow's), and the environment <name>. The configuration allows only
# staged publishing, which is how the action publishes. Run it shortly before
# the release that first publishes the packages: npm expires a configuration
# that hasn't published within 2 days.
#
# Run it on a workstation, logged in to npm (`npm login`) as a user who can
# change the packages' settings, with two-factor authentication enabled.
# Requires npm 11.15.0 or later. Not for CI.
#
# For each directory, reads `name` and `repository` from its package.json, and
# fails before configuring anything if the package is private, has an invalid
# name, sets `publishConfig.access` to "restricted", isn't on npm yet (publish
# its placeholder first), or has a repository that isn't on GitHub, or if the
# packages' repositories differ. Warns if <file> isn't in the repository's
# .github/workflows. A package whose configuration already matches is
# skipped. A package with a configuration that differs is listed and left
# alone: npm allows one per package, so revoke it first. After confirmation,
# creates the rest, 2 seconds apart, as npm recommends. A package that fails
# doesn't stop the others. If any package failed or differs, the script lists
# them at the end and exits with an error; running it again with the same
# arguments finishes the job.

set -euo pipefail

# shellcheck source-path=SCRIPTDIR source=workstation.sh
source "$(dirname "${BASH_SOURCE[0]}")/workstation.sh"

workflow=""
environment=""
dirs=()
while (($# > 0)); do
  case "$1" in
    -h | --help)
      usage "$0"
      exit 0
      ;;
    --workflow | --environment)
      if (($# < 2)); then
        echo "error: $1 needs a value." >&2
        exit 1
      fi
      if [[ "$1" == "--workflow" ]]; then workflow="$2"; else environment="$2"; fi
      shift 2
      ;;
    --workflow=*) workflow="${1#*=}" && shift ;;
    --environment=*) environment="${1#*=}" && shift ;;
    --)
      shift
      dirs+=("$@")
      break
      ;;
    -*)
      echo "error: unknown option $1." >&2
      exit 1
      ;;
    *) dirs+=("$1") && shift ;;
  esac
done
if [[ -z "$workflow" || -z "$environment" || ${#dirs[@]} -eq 0 ]]; then
  usage "$0" >&2
  exit 1
fi
# npm takes the workflow's file name only, not its path.
if [[ ! "$workflow" =~ ^[A-Za-z0-9._-]+\.ya?ml$ ]]; then
  printf 'error: --workflow must be a file name ending in .yml or .yaml, such as release.yml: %q\n' "$workflow" >&2
  exit 1
fi
if [[ "$environment" == -* || "$environment" =~ [[:space:]] ]]; then
  printf 'error: invalid --environment: %q\n' "$environment" >&2
  exit 1
fi

setup 11.15.0

# Usage: github_repository <manifest>
# Prints <owner>/<repo> from the `repository` of <manifest>, or nothing if it
# isn't a GitHub repository.
github_repository() {
  local url
  url="$(jq --raw-output '.repository | if type == "object" then .url else . end // ""' "$1")"
  url="${url#git+}"
  local part='[A-Za-z0-9_.-]+'
  if [[ "$url" =~ ^(https?|git|ssh)://(git@)?github\.com[:/]($part)/($part)/?$ ||
    "$url" =~ ^git@github\.com:($part)/($part)$ ]]; then
    url="${BASH_REMATCH[${#BASH_REMATCH[@]} - 2]}/${BASH_REMATCH[${#BASH_REMATCH[@]} - 1]}"
  elif [[ "$url" =~ ^(github:)?($part)/($part)$ ]]; then
    url="${BASH_REMATCH[2]}/${BASH_REMATCH[3]}"
  else
    return 0
  fi
  echo "${url%.git}"
}

repository=""
names=()
# For each package: "create", "configured" (matches) or "differs".
actions=()
# For each package whose configuration differs: npm's configurations.
existing=()
for dir in "${dirs[@]}"; do
  read_package "$dir"
  repo="$(github_repository "$manifest")"
  if [[ -z "$repo" ]]; then
    echo "error: $name ($manifest) has no GitHub repository in repository.url." >&2
    exit 1
  fi
  if [[ -z "$repository" ]]; then
    repository="$repo"
  elif [[ "$repo" != "$repository" ]]; then
    echo "error: $name's repository is $repo, but ${names[0]}'s is $repository." >&2
    exit 1
  fi
  if [[ -z "$(npm_view "$name" versions)" ]]; then
    echo "error: $name isn't on npm. Publish its placeholder first (publish-placeholder.sh)." >&2
    exit 1
  fi

  # `npm trust` takes only --registry: it rejects a scope's registry option.
  # It prints one JSON object per configuration, and nothing if there is none.
  if ! configs="$(cd "$work" && npm trust list --registry "$registry" --json -- "$name")"; then
    echo "error: 'npm trust list $name' failed." >&2
    exit 1
  fi
  configs="$(jq --slurp --compact-output . <<<"$configs")"
  if [[ "$configs" == "[]" ]]; then
    action=create
  elif jq --exit-status --arg repo "$repository" --arg file "$workflow" --arg env "$environment" '
    any(.[]; .type == "github" and (.repository | ascii_downcase) == ($repo | ascii_downcase)
      and .file == $file and .environment == $env
      and (.permissions // [] | index("createStagedPackage")))' <<<"$configs" >/dev/null; then
    action=configured
  else
    action=differs
  fi
  names+=("$name")
  actions+=("$action")
  existing+=("$configs")
done

root="$(git -C "${dirs[0]}" rev-parse --show-toplevel 2>/dev/null || true)"
if [[ -z "$root" ]]; then
  echo "warning: ${dirs[0]} isn't in a git repository, so $workflow can't be checked." >&2
elif [[ ! -f "$root/.github/workflows/$workflow" ]]; then
  echo "warning: $root/.github/workflows/$workflow not found. npm needs the calling workflow's" >&2
  echo "file name, not a reusable workflow's." >&2
fi

echo "Logged in to $registry as $user."
echo "Will configure each package's trusted publisher as GitHub Actions, staged publishing only:"
echo "  repository:  $repository"
echo "  workflow:    $workflow"
echo "  environment: $environment"
for i in "${!names[@]}"; do
  echo "  ${names[i]} (${actions[i]})"
done

# Usage: report_differs
# Lists the packages whose configuration differs, and returns 1 if there are
# any.
report_differs() {
  local i found=0
  for i in "${!names[@]}"; do
    if [[ "${actions[i]}" != "differs" ]]; then
      continue
    fi
    if ((found == 0)); then
      echo "These packages already have a trusted publisher that differs, left unchanged:" >&2
      found=1
    fi
    echo "  ${names[i]}" >&2
    jq --raw-output '.[] | "    \(.type) \(.repository // "") \(.file // "")" +
      " environment: \(.environment // "none")" +
      " permissions: \(.permissions // [] | join(", ")) (id \(.id))"' <<<"${existing[i]}" >&2
  done
  if ((found == 1)); then
    echo "To replace one, run \`npm trust revoke <package> --id=<id>\`, then this script again." >&2
    return 1
  fi
}

if [[ " ${actions[*]} " != *" create "* ]]; then
  echo
  if ! report_differs; then
    exit 1
  fi
  echo "Nothing to configure."
  exit 0
fi
confirm

echo "npm asks for two-factor authentication on the first change. On its page in the browser,"
echo "choose to skip two-factor authentication for the next 5 minutes, so the rest don't ask."
failed=()
first=1
for i in "${!names[@]}"; do
  if [[ "${actions[i]}" != "create" ]]; then
    continue
  fi
  name="${names[i]}"
  if ((first == 0)); then
    # npm recommends a pause between calls, to avoid rate limiting.
    sleep 2
  fi
  first=0
  echo "Configuring $name."
  if ! (cd "$work" && npm trust github --registry "$registry" --repo "$repository" \
    --file "$workflow" --env "$environment" --allow-stage-publish --yes -- "$name"); then
    echo "error: configuring $name failed." >&2
    failed+=("$name")
  fi
done

echo
status=0
report_differs || status=1
if ((${#failed[@]} > 0)); then
  echo "These packages failed:" >&2
  printf '  %s\n' "${failed[@]}" >&2
  echo "Run the script again with the same arguments to finish them." >&2
  status=1
fi
if ((status != 0)); then
  exit "$status"
fi
echo "Done. Release within 2 days: npm expires a configuration that hasn't published by then."
