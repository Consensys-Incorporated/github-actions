#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Runs before any command that packs or publishes, and removes the
# repository's ability to run code or redirect publishing through the package
# manager. The package manager is read from `packageManager` in the root
# package.json by detect-package-manager.sh: Yarn, or pnpm.
#
# Yarn runs code from the repository: plugins listed in `.yarnrc.yml`, a
# `yarnPath` release, and lifecycle scripts during `yarn pack` and
# `yarn npm publish`. For Yarn:
#
# 1. Yarn is pointed to a minimal configuration file, stored outside of the
#    checkout under a random name, so it cannot be shadowed by a file in the
#    repository. The repository's own `.yarnrc.yml` is never loaded. Its
#    name is the `yarn-rc-filename` step output, which action.yml passes to
#    the later steps that run Yarn as YARN_RC_FILENAME.
#    (YARN_IGNORE_PATH=1, set on every step, ignores `yarnPath`.)
# 2. The user-level `~/.yarnrc.yml` is removed: Yarn always loads it, and it
#    can also list plugins.
# 3. Lifecycle scripts are removed from every workspace, private ones included.
# 4. Packages that redirect publishing to a registry other than
#    `https://registry.npmjs.org` are rejected.
# 5. Workspaces other than the root that name a package manager are rejected:
#    Corepack runs the Yarn that the nearest `package.json` names, so such a
#    workspace could get Yarn 1, which runs `yarn npm publish` as the
#    workspace's own `npm` script. (publish.sh runs the root's Yarn version
#    anyway.)
#
# pnpm runs code from the repository too: `.pnpmfile.cjs` (and any pnpmfile a
# setting names), lifecycle scripts during `pnpm pack`, and config
# dependencies, which `pnpm-workspace.yaml` lists and pnpm installs before any
# command. Its settings come from `pnpm-workspace.yaml`, the repository's
# `.npmrc`, the user's configuration and `PNPM_CONFIG_*` variables. publish.sh
# packs with `--ignore-scripts --ignore-pnpmfile`, in an environment with a
# private, empty home directory and none of the job's `PNPM_CONFIG_*` or
# `npm_config_*` variables, and npm publishes the tarball (stage-publish.sh).
# For pnpm, this script also:
#
# 1. Rejects a public package whose `.npmrc` (the root's, the package's, or
#    one in a directory between them) sets the registry of the package's
#    scope to another registry than `https://registry.npmjs.org`, as for
#    `publishConfig.registry`; then deletes every such `.npmrc`. A `registry` setting without a scope is a
#    mirror for installs, and is ignored, as Yarn's `npmRegistryServer` is.
# 2. Rewrites `pnpm-workspace.yaml` with only its `packages`, `catalog` and
#    `catalogs`, which packing needs, with aliases resolved. Every other
#    setting is dropped, config dependencies and pnpmfile settings among
#    them. Rejects a `pnpm-workspace.yaml` in a package's directory or
#    between it and the root, which pnpm would use instead of the root's.
# 3. Removes the lifecycle scripts pnpm runs when packing or publishing
#    (`prepare`, `publish` and `postpublish` too) from every package, private
#    ones included.
# 4. Rejects a public package whose `publishConfig` has a key other than the
#    manifest fields pnpm replaces when packing (PNPM_PUBLISH_CONFIG_KEYS
#    below), `access` (`public` or `restricted`), and `registry` or
#    `@<scope>:registry` set to `https://registry.npmjs.org`. npm reads a
#    tarball's `publishConfig` as settings, so a key such as `dry-run`, `tag`
#    or a `//<host>/:` token could change what `npm stage publish` does;
#    `directory` would pack another directory than the one the action
#    checked.
# 5. Rejects packages other than the root that name a package manager, as for
#    Yarn.
#
# The packages are the ones workspaces.sh lists from `pnpm-workspace.yaml`,
# which npm-publish-release lists too.
#
# Outputs (to $GITHUB_OUTPUT): yarn-rc-filename for Yarn, and package-manager.

set -euo pipefail

if [[ "${RUNNER_DEBUG:-}" == "1" ]]; then
  set -x
fi

script_path="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
shared_scripts="$script_path/../../shared/scripts"

detected="$("$shared_scripts/detect-package-manager.sh" package.json)"
read -r PACKAGE_MANAGER _ <<<"$detected"
export PACKAGE_MANAGER

# shellcheck source=SCRIPTDIR/environment.sh
source "$script_path/environment.sh"

# The two registry URLs accepted, as JSON strings.
NPM_REGISTRIES='["https://registry.npmjs.org", "https://registry.npmjs.org/"]'

# The publishConfig keys pnpm reads when packing, other than `directory`: the
# manifest fields it replaces with publishConfig's (PUBLISH_CONFIG_WHITELIST
# in pnpm's exportable-manifest), and `executableFiles` and `linkDirectory`.
PNPM_PUBLISH_CONFIG_KEYS='["bin", "browser", "cpu", "es2015", "esnext", "executableFiles", "exports", "imports", "libc", "linkDirectory", "main", "module", "os", "type", "types", "typesVersions", "typings", "umd:main", "unpkg"]'

sanitize_yarn() {
  local rc_filename rc_path locations location manifest registry sanitized
  rc_filename=".yarnrc-$(openssl rand -hex 16).yml"
  rc_path="$(dirname "$PWD")/$rc_filename"
  cat >"$rc_path" <<'EOF'
# Generated by Consensys-Incorporated/github-actions/npm-publish.
enableScripts: false
enableTelemetry: false
injectEnvironmentFiles: []
nodeLinker: node-modules
npmPublishRegistry: "https://registry.npmjs.org"
npmRegistryServer: "https://registry.npmjs.org"
EOF

  export YARN_RC_FILENAME="$rc_filename"

  # Passed to the action's later Yarn steps as a step output, not through
  # $GITHUB_ENV, so the caller's later steps keep their own Yarn configuration.
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    echo "yarn-rc-filename=$rc_filename" >>"$GITHUB_OUTPUT"
  fi

  rm -f "$HOME/.yarnrc.yml"

  # The workspace list is read with the configuration above, so no code from
  # the repository is loaded. In a polyrepo, the root is the only workspace.
  # Private workspaces are included: they aren't published, but their
  # lifecycle scripts are removed anyway.
  locations="$(
    yarn workspaces list --json | jq --raw-output '
      .location |
      if test("[[:cntrl:]]") then
        "::error::A workspace location contains a control character.\n" | halt_error(1)
      else . end
    '
  )"

  while IFS= read -r location; do
    [[ -z "$location" ]] && continue

    manifest="$location/package.json"

    # As JSON, so that it prints on one line.
    registry="$(jq --compact-output 'if .private == true then empty else .publishConfig.registry // empty end' "$manifest")"
    if [[ -n "$registry" && "$registry" != '"https://registry.npmjs.org"' && "$registry" != '"https://registry.npmjs.org/"' ]]; then
      echo "::error::\"$manifest\" sets \"publishConfig.registry\" to $registry. Only \"https://registry.npmjs.org\" is supported."
      exit 1
    fi

    check_package_manager "$location"

    sanitized="$(jq 'del(.scripts.prepublish, .scripts.prepublishOnly, .scripts.prepack, .scripts.postpack)' "$manifest")"
    echo "$sanitized" >"$manifest"
  done <<<"$locations"

  echo "Yarn configuration and lifecycle scripts sanitized."
}

# check_package_manager <location>: fails if <location> is not the root and
# its package.json names a package manager.
check_package_manager() {
  local location="$1" manifest="$1/package.json"
  if [[ "$location" != "." ]] &&
    [[ "$(jq 'has("packageManager") or (.devEngines | type == "object" and has("packageManager"))' "$manifest")" == "true" ]]; then
    echo "::error::\"$manifest\" sets \"packageManager\" or \"devEngines.packageManager\". Only the root package.json may name a package manager."
    exit 1
  fi
}

# check_npmrc <file> <scope>: fails if the .npmrc <file> sets the registry of
# <scope> (e.g. @example) to anything but https://registry.npmjs.org. Lines
# are `key = value`, optionally quoted; `;` and `#` start comments. A value
# with a ${VARIABLE} isn't npm's registry either.
check_npmrc() {
  local file="$1" scope="$2" line key value
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    [[ "$line" == *=* ]] || continue
    key="${line%%=*}"
    value="${line#*=}"
    # Trim, and remove one pair of surrounding quotes.
    key="$(sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//; s/^"(.*)"$/\1/; s/^'"'"'(.*)'"'"'$/\1/' <<<"$key")"
    value="$(sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//; s/^"(.*)"$/\1/; s/^'"'"'(.*)'"'"'$/\1/' <<<"$value")"
    [[ "$key" != [\;#]* ]] || continue
    # npm and pnpm match scopes case-insensitively.
    if [[ "${key,,}" == "${scope,,}:registry" ]] &&
      [[ "$value" != "https://registry.npmjs.org" && "$value" != "https://registry.npmjs.org/" ]]; then
      echo "::error::\"$file\" sets the registry of $scope, a published package's scope, to $(jq --null-input --compact-output --arg value "$value" '$value'). Only \"https://registry.npmjs.org\" is supported."
      exit 1
    fi
  done <"$file"
}

sanitize_pnpm() {
  local locations location dirs dir manifest problem scopes scope npmrc sanitized
  # Errors are printed to stderr as ::error:: commands.
  locations="$("$shared_scripts/workspaces.sh" list pnpm .)"

  # Each package's directory and the directories between it and the root, the
  # root included, once each. workspaces.sh rejects a location with a control
  # character.
  dirs="$(
    while IFS= read -r location; do
      dir="$location"
      echo "$dir"
      while [[ "$dir" != "." ]]; do
        dir="$(dirname -- "$dir")"
        echo "$dir"
      done
    done <<<"$locations" | LC_ALL=C sort -u
  )"

  # The scopes of the public packages, one per line.
  scopes="$(
    while IFS= read -r location; do
      jq --raw-output 'if .private == true then empty else (.name // "" | capture("^(?<scope>@[^/]+)/").scope // empty) end' \
        "$location/package.json"
    done <<<"$locations" | LC_ALL=C sort -u
  )"

  # pnpm uses the pnpm-workspace.yaml nearest to the directory it runs in, so
  # one in a package's directory, or in a directory between it and the root,
  # would replace the root's, which is rewritten below.
  while IFS= read -r dir; do
    if [[ "$dir" != "." ]] && [[ -e "$dir/pnpm-workspace.yaml" || -L "$dir/pnpm-workspace.yaml" ]]; then
      echo "::error::\"$dir/pnpm-workspace.yaml\" is not supported: only the root's pnpm-workspace.yaml is."
      exit 1
    fi
  done <<<"$dirs"

  # .npmrc files: the root's, each package's, and any between them.
  while IFS= read -r dir; do
    npmrc="$dir/.npmrc"
    if [[ -d "$npmrc" && ! -L "$npmrc" ]]; then
      echo "::error::\"$npmrc\" is a directory."
      exit 1
    fi
    if [[ -f "$npmrc" ]]; then
      while IFS= read -r scope; do
        [[ -n "$scope" ]] && check_npmrc "$npmrc" "$scope"
      done <<<"$scopes"
    fi
    rm -f -- "$npmrc"
  done <<<"$dirs"

  if [[ -f pnpm-workspace.yaml ]]; then
    # workspaces.sh checked that yq is mikefarah yq v4 and that the file has
    # one document. explode(.) resolves aliases, whose anchors could be in a
    # dropped setting.
    sanitized="$(yq 'explode(.) | {"packages": .packages, "catalog": .catalog, "catalogs": .catalogs} | with_entries(select(.value != null))' pnpm-workspace.yaml)"
    printf '# Rewritten by Consensys-Incorporated/github-actions/npm-publish.\n%s\n' "$sanitized" >pnpm-workspace.yaml
  fi

  while IFS= read -r location; do
    manifest="$location/package.json"

    # The first problem with a public package's publishConfig, if any.
    problem="$(jq --raw-output --argjson registries "$NPM_REGISTRIES" --argjson keys "$PNPM_PUBLISH_CONFIG_KEYS" '
      if .private == true or (.publishConfig | type) != "object" then empty
      else
        .publishConfig | to_entries[] |
        if .key == "registry" or (.key | test("^@[^/]+:registry$")) then
          if (.value | type) == "string" and (.value | IN($registries[])) then empty
          else "sets \"publishConfig[\(.key | tojson)]\" to \(.value | tojson). Only \"https://registry.npmjs.org\" is supported."
          end
        elif .key == "access" then
          if .value == "public" or .value == "restricted" then empty
          else "sets \"publishConfig.access\" to \(.value | tojson). Only \"public\" and \"restricted\" are supported."
          end
        elif .key | IN($keys[]) then empty
        else "sets \"publishConfig[\(.key | tojson)]\", which is not supported. publishConfig may set access, registry, @<scope>:registry and the fields pnpm replaces when packing: \($keys | join(", "))."
        end
      end
    ' "$manifest" | head -n 1)"
    if [[ -n "$problem" ]]; then
      echo "::error::\"$manifest\" $problem"
      exit 1
    fi

    check_package_manager "$location"

    sanitized="$(jq 'del(.scripts.prepublish, .scripts.prepublishOnly, .scripts.prepack, .scripts.postpack, .scripts.prepare, .scripts.publish, .scripts.postpublish)' "$manifest")"
    echo "$sanitized" >"$manifest"
  done <<<"$locations"

  echo "pnpm configuration and lifecycle scripts sanitized."
}

case "$PACKAGE_MANAGER" in
  yarn) sanitize_yarn ;;
  pnpm) sanitize_pnpm ;;
esac

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  echo "package-manager=$PACKAGE_MANAGER" >>"$GITHUB_OUTPUT"
fi
