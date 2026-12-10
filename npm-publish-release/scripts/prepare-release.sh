#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Determines the release version, the released packages (monorepo) and the
# release notes, in the current directory, the root of a Git repository. Every
# file it reads must be committed at HEAD without changes. Runs no package
# manager or Node.js.
#
# Environment:
#   GH_TOKEN, GITHUB_REPOSITORY: for the tag and release lookups
#   RELEASE_COMMIT_ID: the release commit, to recognize a finished release
#   RELEASE_DIR: directory for notes.md and packages.tsv
#
# Outputs (to $GITHUB_OUTPUT): release-version, mode (monorepo|polyrepo),
#   complete (true if a monorepo release is already finished)
# Exports (to $GITHUB_ENV): RELEASE_NOTES
# Files: $RELEASE_DIR/notes.md; $RELEASE_DIR/packages.tsv (monorepo:
#   "<name>\t<path>\t<version>" per released package, in workspace order)

set -euo pipefail

# shellcheck source=SCRIPTDIR/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

mkdir -p "$RELEASE_DIR"

# print_trace: prints the debug trace with workflow commands stopped.
print_trace() {
  local token
  set +x
  token="$(openssl rand -hex 16)"
  echo "Trace:"
  echo "::stop-commands::$token"
  cat "$RELEASE_DIR/trace"
  echo "::$token::"
}

# The trace shows manifest and changelog text with its raw newlines, so a line
# of it could run a workflow command. With debug logging it is written to a
# file and printed when the script exits, with workflow commands stopped.
if [[ "${RUNNER_DEBUG:-}" == "1" ]]; then
  exec {trace_fd}>"$RELEASE_DIR/trace"
  BASH_XTRACEFD="$trace_fd"
  trap print_trace EXIT
  set -x
fi
notes_file="$RELEASE_DIR/notes.md"
packages_file="$RELEASE_DIR/packages.tsv"
: >"$packages_file"

# A sparse checkout marks the files it leaves out skip-worktree, and
# assume-unchanged hides changes. `git diff` reports neither, so the checks
# below could not see that the working tree differs from HEAD.
if git ls-files -v | awk '!/^H / { found = 1 } END { exit !found }'; then
  echo "::error::Files in the index are marked skip-worktree or assume-unchanged (for example by a sparse checkout), so the working tree cannot be checked against HEAD. Use a full checkout."
  exit 1
fi

require_committed package.json
release_version="$(jq -r '.version // empty' package.json)"
if ! is_semver "$release_version"; then
  echo "::error::The root package.json version '$(escape_data "$release_version")' is not a valid SemVer version."
  exit 1
fi

repository_url="$(jq -r '.repository | objects | .url // empty' package.json)"
if [[ "$repository_url" != https://* && "$repository_url" != git+https://* ]]; then
  echo "::error::The root package.json repository.url '$(escape_data "$repository_url")' must be an https: or git+https: URL."
  exit 1
fi
repository_url="${repository_url#git+}"
repository_url="${repository_url%.git}"
echo "Repository: $(escape_log "$repository_url")"

echo "release-version=$release_version" >>"$GITHUB_OUTPUT"

# The package manager decides where the workspaces are listed. Nothing runs
# it: workspaces.sh reads the files.
detected="$("$SHARED_SCRIPTS/detect-package-manager.sh" package.json)"
read -r package_manager _ <<<"$detected"
echo "Package manager: $package_manager"
case "$package_manager" in
  yarn)
    single_message="No workspaces in package.json"
    monorepo_message="Workspaces in package.json"
    ;;
  pnpm)
    single_message="No packages in pnpm-workspace.yaml"
    monorepo_message="Packages in pnpm-workspace.yaml"
    # The mode and the packages come from this file, so it must be
    # committed if it exists, in the working tree or at HEAD.
    if [[ -e pnpm-workspace.yaml || -L pnpm-workspace.yaml || -n "$(git ls-tree HEAD -- pnpm-workspace.yaml)" ]]; then
      require_committed pnpm-workspace.yaml
    fi
    ;;
  *)
    echo "::error::Unsupported package manager '$(escape_data "$package_manager")'."
    exit 1
    ;;
esac
mode="$("$SHARED_SCRIPTS/workspaces.sh" mode "$package_manager" .)"

if [[ "$mode" == "single" ]]; then
  echo "$single_message: polyrepo release."
  echo "mode=polyrepo" >>"$GITHUB_OUTPUT"
  if [[ ! -f CHANGELOG.md ]]; then
    echo "::error::CHANGELOG.md not found."
    exit 1
  fi
  require_committed CHANGELOG.md
  if ! changelog_section CHANGELOG.md "$release_version" >"$notes_file"; then
    echo "::error::CHANGELOG.md has no section for $release_version."
    exit 1
  fi
else
  echo "$monorepo_message: monorepo release."
  echo "mode=monorepo" >>"$GITHUB_OUTPUT"

  if [[ ! -f release.config.json ]]; then
    echo "::error::release.config.json not found. Monorepos must set {\"versioningStrategy\": \"independent\"}; fixed versioning is not supported."
    exit 1
  fi
  require_committed release.config.json
  strategy="$(jq -r '.versioningStrategy // empty' release.config.json)"
  if [[ "$strategy" != "independent" ]]; then
    echo "::error::release.config.json versioningStrategy is '$(escape_data "$strategy")'. Only 'independent' is supported."
    exit 1
  fi

  workspaces="$("$SHARED_SCRIPTS/workspaces.sh" list "$package_manager" .)"

  # Workspaces are listed from the working tree. Each listed one must be
  # committed, and none committed at HEAD may be missing from the working tree.
  while IFS= read -r location; do
    if [[ "$location" != "." ]]; then
      require_committed "$location/package.json"
    fi
  done <<<"$workspaces"
  if ! git diff --quiet --no-renames --diff-filter=D HEAD -- ':(glob)**/package.json'; then
    echo "::error::package.json files committed at HEAD are missing from the working tree. The release is HEAD, so the files it is made from must be committed."
    exit 1
  fi

  # tag_exists <tag>: 0 if it exists, 1 if not (HTTP 404); exits on other errors.
  tag_exists() {
    local tag="$1" err
    if err="$(gh api "repos/$GITHUB_REPOSITORY/git/ref/tags/$tag" --silent 2>&1)"; then
      return 0
    fi
    if [[ "$err" == *"HTTP 404"* ]]; then
      return 1
    fi
    echo "::error::Could not look up tag $tag: $(escape_data "$err")"
    exit 1
  }

  declare -A seen_names=()
  while IFS= read -r location; do
    manifest="$location/package.json"
    name="$(jq -r '.name // empty' "$manifest")"
    private="$(jq -r '.private' "$manifest")"
    version="$(jq -r '.version // empty' "$manifest")"

    if [[ -n "$name" ]]; then
      if [[ -n "${seen_names[$name]:-}" ]]; then
        echo "::error::Duplicate workspace name $(escape_data "$name"): $location conflicts with ${seen_names[$name]}."
        exit 1
      fi
      seen_names[$name]="$location"
    fi

    if [[ "$private" == "true" || "$version" == "0.0.0" ]]; then
      continue
    fi
    if [[ -z "$name" ]]; then
      echo "::error::$manifest has no name."
      exit 1
    fi
    if ! is_semver "$version"; then
      echo "::error::$manifest version '$(escape_data "$version")' is not a valid SemVer version."
      exit 1
    fi
    # The name goes into a tag, an API path and packages.tsv, so it must be a
    # valid npm package name.
    if [[ ! "$name" =~ ^(@[a-z0-9][a-z0-9._~-]*/)?[a-z0-9][a-z0-9._~-]*$ ]]; then
      echo "::error::$manifest name '$(escape_data "$name")' is not a valid npm package name."
      exit 1
    fi
    # Some valid npm names (with "~" or "..", or a scope ending in ".lock")
    # make tags Git rejects, which would fail only after the release exists.
    if ! git check-ref-format "refs/tags/$name@$version"; then
      echo "::error::$manifest: $name@$version is not a valid Git tag name."
      exit 1
    fi

    if tag_exists "$name@$version"; then
      echo "Skipping $name@$version: already released."
    else
      echo "Releasing $name@$version ($(escape_log "$location"))."
      printf '%s\t%s\t%s\n' "$name" "$location" "$version" >>"$packages_file"
    fi
  done <<<"$workspaces"

  : >"$notes_file"
  first=true
  while IFS=$'\t' read -r name location version; do
    changelog="$location/CHANGELOG.md"
    if [[ ! -f "$changelog" ]]; then
      echo "::error::$changelog not found."
      exit 1
    fi
    require_committed "$changelog"
    if ! section="$(changelog_section "$changelog" "$version")"; then
      echo "::error::$changelog has no section for $version."
      exit 1
    fi
    if [[ -z "${section//[[:space:]]/}" ]]; then
      echo "::error::$changelog has an empty section for $version."
      exit 1
    fi
    if [[ "$first" == false ]]; then
      printf '\n' >>"$notes_file"
    fi
    first=false
    printf '## %s %s\n\n%s\n' "$name" "$version" "$section" >>"$notes_file"
  done <"$packages_file"

  # Every package is tagged already on a re-run after the release finished.
  # If HEAD is the release commit and the release v<version> and its tag are
  # there, nothing is left to do: the Create release step is skipped, and the
  # release's own notes are exported.
  if [[ ! -s "$packages_file" ]]; then
    release_tag="v$release_version"
    error_file="$RELEASE_DIR/gh-error"
    complete=false
    if [[ -n "${RELEASE_COMMIT_ID:-}" && "$(git rev-parse HEAD)" == "$RELEASE_COMMIT_ID" ]]; then
      tag_commit="$(remote_tag_commit "$release_tag" "$error_file")"
      if [[ "$tag_commit" == "$RELEASE_COMMIT_ID" ]]; then
        if gh api "repos/$GITHUB_REPOSITORY/releases/tags/$release_tag" --jq .body >"$notes_file" 2>"$error_file"; then
          complete=true
        elif ! grep -qF "HTTP 404" "$error_file"; then
          echo "::error::Could not look up release $release_tag: $(escape_data "$(cat "$error_file")")"
          exit 1
        fi
      fi
    fi
    if [[ "$complete" == false ]]; then
      echo "::error::No packages to release: every public package's current version is already tagged."
      exit 1
    fi
    echo "Release $release_tag and every package's tag already exist at $RELEASE_COMMIT_ID: nothing to create."
    echo "complete=true" >>"$GITHUB_OUTPUT"
  fi
fi

if [[ -z "$(tr -d '[:space:]' <"$notes_file")" ]]; then
  echo "::error::The release notes are empty."
  exit 1
fi

# RELEASE_NOTES reaches the environment of every later step, and Linux does
# not start a process with an environment string over 131072 bytes, counting
# "RELEASE_NOTES=" and a NUL. The value is the file without its last newline.
notes_bytes="$(wc -c <"$notes_file" | tr -d ' ')"
if [[ -z "$(tail -c 1 "$notes_file")" ]]; then
  notes_bytes=$((notes_bytes - 1))
fi
if ((notes_bytes > 131072 - 15)); then
  echo "::error::The release notes are $notes_bytes bytes. They are exported as RELEASE_NOTES, and Linux does not start a process with an environment value over 128 KiB, so every later step of the job would fail."
  exit 1
fi

# The notes are free text from the changelogs: print them with workflow
# commands stopped, so that a line in them cannot run one.
stop_token="$(openssl rand -hex 16)"
echo "Release notes:"
echo "::stop-commands::$stop_token"
printf '%s\n' "$(cat "$notes_file")"
echo "::$stop_token::"

# Export the notes with a random delimiter that cannot occur in them.
delimiter="EOF_$(openssl rand -hex 16)"
if grep -qF "$delimiter" "$notes_file"; then
  echo "::error::Release notes contain the delimiter."
  exit 1
fi
{
  echo "RELEASE_NOTES<<$delimiter"
  cat "$notes_file"
  echo "$delimiter"
} >>"$GITHUB_ENV"
