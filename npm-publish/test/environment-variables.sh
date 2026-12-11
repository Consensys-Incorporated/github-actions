#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Tests that scripts/environment.sh unsets the job's YARN_* variables, in any
# case (Yarn matches their names case-insensitively), which would otherwise
# override the configuration file the action writes (e.g. redirect publishing
# to another registry), and keeps only the ones the action sets itself; and
# that it stops Corepack from reading COREPACK_* variables from the
# repository's `.corepack.env`.
#
# Usage: test/environment-variables.sh

set -euo pipefail

ACTION_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENVIRONMENT_SCRIPT="$ACTION_DIR/scripts/environment.sh"
failures=0

# yarn_environment [VAR=value...]: sources environment.sh with the given
# variables and nothing else in the environment, under the same shell options
# as the action's scripts, and prints the YARN_* variables left, in any case,
# sorted, or an error if environment.sh fails.
yarn_environment() {
  # shellcheck disable=SC2016 # Expanded by the inner shell.
  env -i PATH="$PATH" PACKAGE_MANAGER=yarn "$@" bash -euo pipefail -c '
    source "$1"
    env | grep -i "^yarn_" | LC_ALL=C sort || true
  ' _ "$ENVIRONMENT_SCRIPT" || echo "environment.sh failed with exit code $?"
}

check() {
  local name="$1" expected="$2" actual="$3"
  if [[ "$actual" == "$expected" ]]; then
    echo "ok - $name"
  else
    echo "not ok - $name"
    echo "    expected: ${expected//$'\n'/ }"
    echo "    actual:   ${actual//$'\n'/ }"
    failures=$((failures + 1))
  fi
}

# Each of these changes where or how Yarn publishes, or what code it runs.
hostile=(
  YARN_NPM_REGISTRY_SERVER=https://example.invalid
  YARN_NPM_PUBLISH_REGISTRY=https://example.invalid
  YARN_NPM_SCOPES='{"consensys-incorporated-test":{"npmPublishRegistry":"https://example.invalid"}}'
  YARN_NPM_AUTH_IDENT=user:password
  YARN_NPM_ALWAYS_AUTH=true
  YARN_HTTPS_PROXY=http://example.invalid
  YARN_HTTP_PROXY=http://example.invalid
  YARN_ENABLE_SCRIPTS=true
  YARN_NODE_LINKER=pnp
  YARN_INJECT_ENVIRONMENT_FILES=.env
  YARN_YARN_PATH=.yarn/releases/canary.cjs
  YARN_PLUGINS=.yarn/plugins/canary.cjs
  YARN_CACHE_FOLDER=/tmp/yarn-cache
  # Yarn reads these too: it matches names case-insensitively.
  yarn_rc_filename=.yarnrc.yml
  yarn_npm_publish_registry=https://example.invalid
  Yarn_Npm_Registry_Server=https://example.invalid
  yarn_https_proxy=http://example.invalid
  yarn_npm_auth_token=other-token
  yarn_ignore_path=0
  # The action publishes only with OIDC, which a token interferes with.
  YARN_NPM_AUTH_TOKEN=token
)

kept=(
  YARN_IGNORE_PATH=1
  YARN_RC_FILENAME=.yarnrc-test.yml
)

check "hostile YARN_* variables are unset; the action's own are kept with their values" \
  "$(printf '%s\n' "${kept[@]}")" \
  "$(yarn_environment "${hostile[@]}" "${kept[@]}" NOT_YARN_VARIABLE=1)"

check "only hostile YARN_* variables: none left" \
  "" "$(yarn_environment "${hostile[@]}")"

check "no YARN_* variables: succeeds" \
  "" "$(yarn_environment)"

# Variables that merely contain YARN_ are left alone.
# shellcheck disable=SC2016 # Expanded by the inner shell.
actual="$(env -i PATH="$PATH" PACKAGE_MANAGER=yarn MY_YARN_SETTING=1 bash -euo pipefail -c '
  source "$1"
  printf "%s" "${MY_YARN_SETTING:-}"
' _ "$ENVIRONMENT_SCRIPT" || echo "environment.sh failed with exit code $?")"
check "other variables are kept" "1" "$actual"

# pnpm_environment <package manager> [VAR=value...]: like yarn_environment,
# with PACKAGE_MANAGER set, and prints the pnpm_config_* and npm_config_*
# variables left, in any case.
pnpm_environment() {
  local package_manager="$1"
  shift
  # shellcheck disable=SC2016 # Expanded by the inner shell.
  env -i PATH="$PATH" PACKAGE_MANAGER="$package_manager" "$@" bash -euo pipefail -c '
    source "$1"
    env | grep -iE "^(pnpm|npm)_config_" | LC_ALL=C sort || true
  ' _ "$ENVIRONMENT_SCRIPT" || echo "environment.sh failed with exit code $?"
}

# Each of these changes where pnpm publishes, or what code it runs.
pnpm_hostile=(
  PNPM_CONFIG_REGISTRY=https://example.invalid
  PNPM_CONFIG_PNPMFILE=/tmp/canary.cjs
  pnpm_config_pnpmfile=/tmp/canary.cjs
  PNPM_CONFIG_GLOBAL_PNPMFILE=/tmp/canary.cjs
  pnpm_config_ignore_pnpmfile=false
  Pnpm_Config_Ignore_Scripts=false
  npm_config_registry=https://example.invalid
  NPM_CONFIG_USERCONFIG=/tmp/npmrc
  npm_config_global_pnpmfile=/tmp/canary.cjs
)

check "pnpm: PNPM_CONFIG_* and npm_config_* variables are unset, in any case" \
  "" "$(pnpm_environment pnpm "${pnpm_hostile[@]}")"

check "pnpm: YARN_* variables are unset too, the action's own kept" \
  "$(printf '%s\n' "${kept[@]}")" \
  "$(yarn_environment PACKAGE_MANAGER=pnpm "${hostile[@]}" "${kept[@]}")"

check "Yarn: PNPM_CONFIG_* and npm_config_* variables are kept" \
  "$(printf '%s\n' "${pnpm_hostile[@]}" | LC_ALL=C sort)" \
  "$(pnpm_environment yarn "${pnpm_hostile[@]}")"

check "an unsupported package manager fails" \
  "::error::Unsupported package manager: npm"$'\n'"environment.sh failed with exit code 1" \
  "$(pnpm_environment npm 2>&1)"

# shellcheck disable=SC2016 # Expanded by the inner shell.
actual="$(env -i PATH="$PATH" bash -euo pipefail -c 'source "$1"' _ "$ENVIRONMENT_SCRIPT" 2>&1 || echo "failed")"
check "PACKAGE_MANAGER unset fails" "true" "$([[ "$actual" == *"PACKAGE_MANAGER must be set"*failed ]] && echo true)"

# bash can't unset variables whose names aren't valid shell names, such as
# npm_config_@scope:registry, but passes them on to child processes. run_pnpm
# (pnpm.sh) runs pnpm with an empty environment, so pnpm doesn't see them.
SHIM_DIR="$(mktemp -d "${TMPDIR:-/tmp}/npm-publish-env-shim.XXXXXX")"
cat >"$SHIM_DIR/corepack" <<'EOF'
#!/usr/bin/env bash
env | grep -iE '^(pnpm|npm|yarn)_|^NODE_OPTIONS=|^HOME=|^COREPACK_ENV_FILE=|^HTTPS_PROXY=' | sed "s|^HOME=$TMPDIR/npm-publish-pnpm-home\..*|HOME=private|" | LC_ALL=C sort
echo "args: $*"
EOF
chmod +x "$SHIM_DIR/corepack"
# Control: bash passes them on.
# shellcheck disable=SC2016 # Expanded by the inner shell.
actual="$(env -i PATH="$SHIM_DIR:$PATH" 'npm_config_@scope:registry=https://example.invalid' PACKAGE_MANAGER=pnpm \
  bash -c 'source "$1"; corepack' _ "$ENVIRONMENT_SCRIPT" 2>&1 | grep -c '^npm_config_@scope:registry=' || true)"
check "control: environment.sh leaves npm_config_@scope:registry to child processes" "1" "$actual"
# shellcheck disable=SC2016 # Expanded by the inner shell.
actual="$(env -i PATH="$SHIM_DIR:$PATH" HOME="$SHIM_DIR" TMPDIR="$SHIM_DIR" PACKAGE_MANAGER=pnpm \
  'npm_config_@scope:registry=https://example.invalid' 'pnpm_config_@scope:registry=https://example.invalid' \
  NODE_OPTIONS=--require=/tmp/canary.cjs HTTPS_PROXY=http://proxy.example:8080 bash -euo pipefail -c '
    source "$1"
    source "$2"
    ROOT_PNPM_VERSION=12.26.0 run_pnpm pack --json
  ' _ "$ENVIRONMENT_SCRIPT" "$ACTION_DIR/scripts/pnpm.sh" 2>&1 || echo "run_pnpm failed with exit code $?")"
check "run_pnpm: pnpm sees no invalid-named npm_config_/pnpm_config_ variables or NODE_OPTIONS; gets a private HOME and the proxy" \
  "COREPACK_ENV_FILE=0"$'\n'"HOME=private"$'\n'"HTTPS_PROXY=http://proxy.example:8080"$'\n'"args: pnpm@12.26.0 pack --json" \
  "$actual"
rm -r "$SHIM_DIR"

# With real Corepack: a `.corepack.env` in the project can allow a URL as the
# `packageManager`, so that `yarn` would download and run any script.
# environment.sh stops Corepack from reading that file.
PROJECT="$(mktemp -d "${TMPDIR:-/tmp}/npm-publish-corepack.XXXXXX")"
echo '{"packageManager": "yarn@https://example.invalid/yarn.js"}' >"$PROJECT/package.json"
echo 'COREPACK_ENABLE_UNSAFE_CUSTOM_URLS=1' >"$PROJECT/.corepack.env"
# corepack_yarn [environment.sh]: runs `corepack yarn --version` in $PROJECT,
# after sourcing the given script if any, and prints its output.
corepack_yarn() {
  # shellcheck disable=SC2016 # Expanded by the inner shell.
  (cd "$PROJECT" && env -i PATH="$PATH" HOME="$PROJECT" COREPACK_HOME="$PROJECT/corepack" PACKAGE_MANAGER=yarn bash -c '
    if [[ -n "$1" ]]; then source "$1"; fi
    corepack yarn --version 2>&1
  ' _ "$@" || true)
}
# corepack_outcome <output>: "tried" if Corepack requested the URL, "refused"
# if it rejected it, or the output otherwise.
corepack_outcome() {
  if [[ "$1" == *"request to https://example.invalid/yarn.js"* ]]; then
    echo tried
  elif [[ "$1" == *"Illegal use of URL for known package manager"* ]]; then
    echo refused
  else
    echo "$1"
  fi
}
# Control: without environment.sh, Corepack reads the file and tries the URL.
check "control: Corepack reads .corepack.env without environment.sh" \
  "tried" "$(corepack_outcome "$(corepack_yarn)")"
check "Corepack ignores .corepack.env after environment.sh" \
  "refused" "$(corepack_outcome "$(corepack_yarn "$ENVIRONMENT_SCRIPT")")"
rm -r "$PROJECT"

if ((failures > 0)); then
  echo "$failures failure(s)"
  exit 1
fi
echo "All tests passed."
