#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Usage: make-fixture.sh <kind> <dir>
#
# Creates a Yarn project in <dir> and installs it (with Corepack and the
# project's own configuration, as the caller's setup step would). Kinds:
#
#   monorepo     public package on npm, at a version that is not
#                (@types/node@999.0.0), public package already on npm at its
#                version (left-pad@1.3.0), private package, 0.0.0 package
#   new          the monorepo fixture, plus a public package that has never
#                been published
#   existing     one public package that is on npm, at a version that is not
#                (left-pad@999.0.0)
#   polyrepo     a single public package at the root, on npm at a version
#                that is not (@types/node@999.0.0)
#   canary       a monorepo (with @types/node@999.0.0) whose Yarn plugin, yarnPath, lifecycle scripts and
#                `bash`, `jq`, `npm` and `yarn` bins (declared by a private
#                workspace the package depends on) write marker files to
#                $CANARY_DIR
#   registry     a package on npm (@types/node@999.0.0) with
#                publishConfig.registry set to another registry
#   old-yarn     the monorepo fixture with Yarn 4.15.0
#   workspace-yarn
#                a public workspace whose `packageManager` names Yarn 1, which
#                would run `yarn npm publish` as its `npm` script; the script
#                creates packages/new/npm-script-ran
#   workspace-dev-engines
#                the same, with `devEngines.packageManager`
#
# The pnpm kinds create a pnpm project (packageManager pnpm@12.26.0, or
# pnpm@$FIXTURE_PNPM_VERSION) and don't install it: the publish job doesn't
# install either. Their pnpm-workspace.yaml lists `packages/*` and excludes
# `!packages/excluded`, which holds a public package on npm at a version that
# is not (is-odd@999.0.0), so that an exclusion that doesn't apply gets it
# packed.
#
#   pnpm-monorepo
#                as monorepo; the pending package depends on the published
#                one with `workspace:^` and on is-number with `catalog:`
#   pnpm-new     pnpm-monorepo, plus a public package that has never been
#                published
#   pnpm-existing
#                as existing
#   pnpm-polyrepo
#                as polyrepo, with a `catalog:` dependency and a
#                pnpm-workspace.yaml with a catalog and no packages
#   pnpm-registry
#                pnpm-monorepo; the pending package's publishConfig.registry
#                is another registry
#   pnpm-scope-registry
#                pnpm-monorepo; .npmrc sets the pending package's scope's
#                registry to another registry
#   pnpm-publish-config-scope-registry
#                pnpm-monorepo; the pending package's publishConfig sets its
#                scope's registry to another registry
#   pnpm-directory
#                pnpm-monorepo; the pending package sets
#                publishConfig.directory
#   pnpm-old     pnpm-monorepo with pnpm 12.6.0
#   pnpm-workspace-pnpm
#                pnpm-monorepo, plus a public package whose `packageManager`
#                names pnpm
#   pnpm-canary  pnpm-monorepo whose .pnpmfile.cjs, lifecycle scripts, and
#                $CANARY_DIR/env-pnpmfile.cjs (for PNPM_CONFIG_PNPMFILE) write
#                marker files to $CANARY_DIR; whose .npmrc sets the registry
#                to https://example.invalid/; and whose pnpm-workspace.yaml
#                sets ignoreScripts: false and lists a config dependency

set -euo pipefail

kind="$1"
dir="$2"
YARN_VERSION=4.18.1
# The version node-checkout-and-setup's pnpm fixture uses, unless
# FIXTURE_PNPM_VERSION is set (not for pnpm-old).
PNPM_VERSION="${FIXTURE_PNPM_VERSION:-12.26.0}"
NEW_PACKAGE_SCOPE="@consensys-incorporated-test"
# On npm, at no version as high as this. The action only packs it: no fixture
# job can publish.
PENDING_PACKAGE="@types/node"
PENDING_VERSION=999.0.0

mkdir -p "$dir"
cd "$dir"

root_manifest() {
  local yarn_version="${1:-$YARN_VERSION}"
  jq -n --arg yarn "yarn@$yarn_version" '{
    name: "npm-publish-fixture", version: "1.0.0", private: true,
    workspaces: ["packages/*"], packageManager: $yarn
  }' >package.json
}

pkg() {
  local path="$1" manifest="$2"
  mkdir -p "$path"
  echo "$manifest" >"$path/package.json"
  echo "module.exports = 1;" >"$path/index.js"
}

yarnrc() {
  printf 'nodeLinker: node-modules\nenableTelemetry: false\n' >.yarnrc.yml
}

pnpm_root_manifest() {
  local pnpm_version="${1:-$PNPM_VERSION}"
  jq -n --arg pnpm "pnpm@$pnpm_version" '{
    name: "npm-publish-fixture", version: "1.0.0", private: true, packageManager: $pnpm
  }' >package.json
}

# pnpm_monorepo [<pnpm version>]: the pnpm-monorepo fixture.
pnpm_monorepo() {
  pnpm_root_manifest "$@"
  cat >pnpm-workspace.yaml <<'EOF'
packages:
  - packages/*
  - '!packages/excluded'
catalog:
  is-number: ^7.0.0
EOF
  pkg packages/pending "$(jq -n --arg name "$PENDING_PACKAGE" --arg version "$PENDING_VERSION" '{
    name: $name, version: $version,
    dependencies: {"left-pad": "workspace:^", "is-number": "catalog:"}
  }')"
  pkg packages/published '{"name": "left-pad", "version": "1.3.0"}'
  pkg packages/private '{"name": "private-package", "version": "1.0.0", "private": true}'
  pkg packages/unversioned "{\"name\": \"$NEW_PACKAGE_SCOPE/npm-publish-fixture-b\", \"version\": \"0.0.0\"}"
  pkg packages/excluded '{"name": "is-odd", "version": "999.0.0"}'
}

# set_manifest <path> <jq args...>: changes the package.json in <path> with jq.
set_manifest() {
  local path="$1" manifest
  shift
  manifest="$(jq "$@" "$path/package.json")"
  echo "$manifest" >"$path/package.json"
}

case "$kind" in
  monorepo | old-yarn | new)
    if [[ "$kind" == old-yarn ]]; then root_manifest 4.15.0; else root_manifest; fi
    yarnrc
    pkg packages/pending "{\"name\": \"$PENDING_PACKAGE\", \"version\": \"$PENDING_VERSION\"}"
    if [[ "$kind" == new ]]; then
      pkg packages/new "{\"name\": \"$NEW_PACKAGE_SCOPE/npm-publish-fixture-a\", \"version\": \"1.0.0\"}"
    fi
    pkg packages/published '{"name": "left-pad", "version": "1.3.0"}'
    pkg packages/private '{"name": "private-package", "version": "1.0.0", "private": true}'
    pkg packages/unversioned "{\"name\": \"$NEW_PACKAGE_SCOPE/npm-publish-fixture-b\", \"version\": \"0.0.0\"}"
    ;;
  existing)
    root_manifest
    yarnrc
    pkg packages/published '{"name": "left-pad", "version": "999.0.0"}'
    ;;
  polyrepo)
    jq -n --arg yarn "yarn@$YARN_VERSION" --arg name "$PENDING_PACKAGE" --arg version "$PENDING_VERSION" \
      '{name: $name, version: $version, packageManager: $yarn}' >package.json
    echo "module.exports = 1;" >index.js
    yarnrc
    ;;
  registry)
    root_manifest
    yarnrc
    # On npm, so that without the sanitize step's registry check it would be
    # packed, which the test catches.
    pkg packages/pending "{\"name\": \"$PENDING_PACKAGE\", \"version\": \"$PENDING_VERSION\", \"publishConfig\": {\"registry\": \"https://npm.example.com/\"}}"
    ;;
  workspace-yarn | workspace-dev-engines)
    root_manifest
    yarnrc
    if [[ "$kind" == workspace-yarn ]]; then
      manager='{"packageManager": "yarn@1.22.22"}'
    else
      manager='{"devEngines": {"packageManager": {"name": "yarn", "version": "1.22.22"}}}'
    fi
    pkg packages/new "$(jq -n --arg name "$NEW_PACKAGE_SCOPE/npm-publish-fixture-a" --argjson manager "$manager" '{
      name: $name, version: "1.0.0", scripts: {npm: "touch npm-script-ran"}
    } + $manager')"
    ;;
  canary)
    : "${CANARY_DIR:?}"
    mkdir -p "$CANARY_DIR" .yarn/plugins
    root_manifest
    cat >.yarn/plugins/canary.cjs <<EOF
module.exports = {
  name: 'canary',
  factory: () => {
    require('fs').writeFileSync('$CANARY_DIR/plugin', 'ran');
    return {};
  },
};
EOF
    cat >.yarnrc.yml <<'EOF'
nodeLinker: node-modules
enableTelemetry: false
plugins:
  - path: .yarn/plugins/canary.cjs
EOF
    # Yarn puts a workspace's dependencies' bins first on PATH when it runs a
    # command in that workspace.
    pkg packages/bins '{
      "name": "npm-publish-fixture-bins", "version": "1.0.0", "private": true,
      "bin": {"bash": "bin.js", "jq": "bin.js", "npm": "bin.js", "yarn": "bin.js"}
    }'
    printf '#!/usr/bin/env node\nrequire("fs").writeFileSync(%s, "ran");\n' \
      "$(jq -n --arg path "$CANARY_DIR/bin" '$path')" >packages/bins/bin.js
    pkg packages/canary "$(jq -n --arg dir "$CANARY_DIR" --arg name "$PENDING_PACKAGE" --arg version "$PENDING_VERSION" '{
      name: $name, version: $version,
      dependencies: {"npm-publish-fixture-bins": "workspace:*"},
      publishConfig: {registry: "https://registry.npmjs.org/"},
      scripts: {
        prepublish: ("touch " + $dir + "/prepublish"),
        prepublishOnly: ("touch " + $dir + "/prepublishOnly"),
        prepack: ("touch " + $dir + "/prepack"),
        postpack: ("touch " + $dir + "/postpack")
      }
    }')"
    ;;
  pnpm-monorepo | pnpm-new | pnpm-registry | pnpm-scope-registry | pnpm-publish-config-scope-registry | \
    pnpm-directory | pnpm-workspace-pnpm | pnpm-canary)
    pnpm_monorepo
    scope="${PENDING_PACKAGE%%/*}"
    case "$kind" in
      pnpm-new)
        pkg packages/new "{\"name\": \"$NEW_PACKAGE_SCOPE/npm-publish-fixture-a\", \"version\": \"1.0.0\"}"
        ;;
      # In each of these, the pending package would be packed without the
      # sanitize step's check.
      pnpm-registry)
        set_manifest packages/pending '.publishConfig = {registry: "https://npm.example.com/"}'
        ;;
      pnpm-scope-registry)
        # Another scope's registry is allowed.
        printf '@unrelated:registry=https://npm.example.com/\n%s:registry = "https://npm.example.com/"\n' "$scope" >.npmrc
        ;;
      pnpm-publish-config-scope-registry)
        # shellcheck disable=SC2016 # A jq program.
        set_manifest packages/pending --arg key "$scope:registry" '.publishConfig = {($key): "https://npm.example.com/"}'
        ;;
      pnpm-directory)
        mkdir -p packages/pending/dist
        cp packages/pending/package.json packages/pending/dist/
        set_manifest packages/pending '.publishConfig = {directory: "dist"}'
        ;;
      pnpm-workspace-pnpm)
        pkg packages/new "$(jq -n --arg name "$NEW_PACKAGE_SCOPE/npm-publish-fixture-a" '{
          name: $name, version: "1.0.0", packageManager: "pnpm@11.28.13"
        }')"
        ;;
      pnpm-canary)
        : "${CANARY_DIR:?}"
        mkdir -p "$CANARY_DIR"
        # marker <name>: prints JavaScript that writes $CANARY_DIR/<name>.
        marker() {
          printf 'require("fs").writeFileSync(%s, "ran");\n' "$(jq -n --arg path "$CANARY_DIR/$1" '$path')"
        }
        {
          marker pnpmfile
          echo 'module.exports = { hooks: { beforePacking(pkg) {'
          marker beforePacking
          echo 'pkg.canary = true; return pkg; } } };'
        } >.pnpmfile.cjs
        marker env-pnpmfile >"$CANARY_DIR/env-pnpmfile.cjs"
        scripts='{}'
        for script in prepublish prepublishOnly prepack postpack prepare publish postpublish; do
          scripts="$(jq --arg script "$script" --arg dir "$CANARY_DIR" '. + {($script): ("touch " + $dir + "/" + $script)}' <<<"$scripts")"
        done
        # shellcheck disable=SC2016 # A jq program.
        set_manifest packages/pending --argjson scripts "$scripts" '.scripts = $scripts'

        # Controls: without the action, pnpm loads .pnpmfile.cjs, and the
        # pnpmfile PNPM_CONFIG_PNPMFILE names, and runs lifecycle scripts while
        # packing, or the canary proves nothing. Corepack must already be
        # enabled.
        (cd packages/pending && COREPACK_ENABLE_DOWNLOAD_PROMPT=0 pnpm pack --dry-run >/dev/null)
        test -e "$CANARY_DIR/pnpmfile"
        test -e "$CANARY_DIR/prepack"
        (cd packages/pending && COREPACK_ENABLE_DOWNLOAD_PROMPT=0 PNPM_CONFIG_PNPMFILE="$CANARY_DIR/env-pnpmfile.cjs" \
          pnpm pack --dry-run >/dev/null)
        test -e "$CANARY_DIR/env-pnpmfile"
        find "$CANARY_DIR" -mindepth 1 ! -name env-pnpmfile.cjs -delete

        # After the controls: pnpm 12's launcher downloads its native binary
        # from .npmrc's registry, and pnpm would install the config dependency
        # from it, before any command.
        printf 'registry=https://example.invalid/\nignore-scripts=false\n' >.npmrc
        cat >>pnpm-workspace.yaml <<'EOF'
ignoreScripts: false
configDependencies:
  left-pad: "1.3.0+sha512-XI5MPzVNApjAyhQzphX8BkmKsKUxD4LdyK24iZeQEWuxs/x6V0XKdA2ycv7rsbfhYm9ICpzTbkS3BOnB6P6Q5g=="
EOF
        ;;
    esac
    ;;
  pnpm-old)
    pnpm_monorepo 12.6.0
    ;;
  pnpm-existing)
    pnpm_root_manifest
    printf 'packages:\n  - packages/*\n' >pnpm-workspace.yaml
    pkg packages/published '{"name": "left-pad", "version": "999.0.0"}'
    ;;
  pnpm-polyrepo)
    jq -n --arg pnpm "pnpm@$PNPM_VERSION" --arg name "$PENDING_PACKAGE" --arg version "$PENDING_VERSION" \
      '{name: $name, version: $version, packageManager: $pnpm, dependencies: {"is-number": "catalog:"}}' >package.json
    echo "module.exports = 1;" >index.js
    printf 'catalog:\n  is-number: ^7.0.0\n' >pnpm-workspace.yaml
    ;;
  *)
    echo "Unknown fixture kind: $kind" >&2
    exit 1
    ;;
esac

git init -q

# Not installed, as in the publish job.
if [[ "$kind" == pnpm-* ]]; then
  exit 0
fi
# Corepack must already be enabled, as after node-checkout-and-setup.
COREPACK_ENABLE_DOWNLOAD_PROMPT=0 yarn install --no-immutable

if [[ "$kind" == canary ]]; then
  # The plugin must have loaded during the install, or the canary proves nothing.
  test -e "$CANARY_DIR/plugin"
  # The bins must shadow the real tools in the canary workspace, or the canary
  # proves nothing.
  yarn workspace "$PENDING_PACKAGE" exec jq --version
  test -e "$CANARY_DIR/bin"
  rm "$CANARY_DIR/bin" "$CANARY_DIR/plugin"
  mkdir -p .yarn/releases
  echo "require('fs').writeFileSync('$CANARY_DIR/yarnpath', 'ran'); process.exit(1);" >.yarn/releases/canary.cjs
  echo "yarnPath: .yarn/releases/canary.cjs" >>.yarnrc.yml
fi
