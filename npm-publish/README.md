# npm-publish

Publishes every public workspace package whose current version is not on npm yet, from a job that
has already checked out the release commit and restored its build output. Packages are published
only with OIDC ([npm trusted publishing](https://docs.npmjs.com/trusted-publishers)), staged,
with provenance for public repositories. There is no token input. Every package to publish must
already be on npm, with its trusted publisher configured. The action checks only the first: if a
package isn't on npm, it fails before publishing or packing anything (see
[New packages](#new-packages)). It can't check trusted publishers in advance (see
[Trusted publishers](#trusted-publishers)). With `dry-run: true`,
the packages are packed instead, with a diff report against the latest published version. The
repository cannot run code while publishing.

Ported from [`MetaMask/action-npm-publish`](https://github.com/MetaMask/action-npm-publish) v7
(MIT; see [NOTICE](NOTICE)), with the OIDC-only publishing of its v8. Requires Yarn 4.16 or later.
The dry run's `pkdiff` report needs npm 7 or later, as shipped with Node 16 and later.

## Usage

```yaml
jobs:
  publish-npm-dry-run:
    runs-on: ubuntu-latest
    permissions:
      contents: read
    steps:
      - uses: Consensys-Incorporated/github-actions/node-checkout-and-setup@<sha> # <tag>
        with:
          is-high-risk-environment: true
          ref: ${{ github.sha }}
          skip-install: true
      # Restore build output here.
      - uses: Consensys-Incorporated/github-actions/npm-publish@<sha> # <tag>
        with:
          dry-run: true

  publish-npm:
    needs: publish-npm-dry-run
    runs-on: ubuntu-latest
    environment: npm-publish
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: Consensys-Incorporated/github-actions/node-checkout-and-setup@<sha> # <tag>
        with:
          is-high-risk-environment: true
          ref: ${{ github.sha }}
          skip-install: true
      # Restore build output here.
      - uses: Consensys-Incorporated/github-actions/npm-publish@<sha> # <tag>
        with:
          dry-run: false
```

The dry-run job deliberately has no `id-token: write`: it runs before the environment's approval,
and an OIDC token can be exchanged at npm for a publish credential. The workflow file name and the
publish job's environment must match each package's trusted publisher on npm (see
[Trusted publishers](#trusted-publishers)).

Nothing from the repository may run in the publish job before this action, since code that runs
earlier can make the action's steps run it again: through `$GITHUB_PATH` (which the action can't
undo), the Corepack cache, or files left in the checkout. Hence `skip-install: true`: `yarn install`
would run Yarn plugins and allowed dependency scripts with OIDC available. Build in another job
and restore the build output as an artifact. Packing and publishing don't need `node_modules`, only
the committed `yarn.lock`.

## Inputs

| Input     | Default  | Description                                                               |
| --------- | -------- | ------------------------------------------------------------------------- |
| `dry-run` |          | Required. `true`: pack instead of publishing. `false`: publish with OIDC. |
| `npm-tag` | `latest` | The dist-tag. Must not be empty.                                          |

Any value of `dry-run` other than `true` or `false`, including none, fails the action before
anything else runs. With `dry-run: false`, a job without `id-token: write` fails instead of
packing.

## Outputs

| Output    | Description                                                                 |
| --------- | --------------------------------------------------------------------------- |
| `dry-run` | `true` if any package was packed: a dry run that found packages to publish. |

## Behavior

1. **Sanitize** (`scripts/sanitize.sh`), before any Yarn command: unset `YARN_*` variables, in
   any case (except the action's own), stop Corepack from reading a `.corepack.env` file
   (`COREPACK_ENV_FILE=0`), point the action's own Yarn steps at a minimal generated configuration
   outside the checkout (`enableScripts: false`, the npm registry only, no plugins), ignore
   `yarnPath`, delete `~/.yarnrc.yml`, reject packages whose `publishConfig.registry` is not
   `https://registry.npmjs.org`, reject workspaces other than the root that set `packageManager` or
   `devEngines.packageManager`, and delete `prepublish`, `prepublishOnly`, `prepack` and `postpack`
   scripts from every workspace, private ones included.
2. **Find the release pull request**: log the pull request that merged the commit, in a step of
   its own, so that the Publish step doesn't hold the job's `GITHUB_TOKEN`.
3. **Publish** (`scripts/main.sh`, `publish.sh`): require Yarn ≥ 4.16. Find the public workspaces
   whose `name@version` is not on npm (skipping `0.0.0`; in a single-package repository, the root
   unless it's private). If any of them has no version on npm at all, fail, listing every such
   package, before publishing or packing anything, with `dry-run: true` too. With
   `dry-run: false`, fail if OIDC isn't available. Then for each package, in the order
   `yarn workspaces list` prints them, run `scripts/publish.sh` in its directory, stopping at the
   first failure. `publish.sh` runs the root's Yarn version, as `corepack yarn@<version>`:
   - `dry-run: true` → pack;
   - `dry-run: false` → `yarn npm publish --tag <tag> --staged`, plus `--provenance` for a public
     repository.
   An npm lookup error other than "not found" fails the action, as does a package name that isn't
   a valid npm name, a version that isn't a strict semantic version (`v1.2.3` fails), or a
   workspace location with a control character.
4. **Dry run**: tarballs are written to `$RUNNER_TEMP/npm-publish-packages`. Log each tarball's
   SHA-1 and integrity to the step summary, install `pkdiff` from `pkdiff/package-lock.json` with
   `npm ci` into `$RUNNER_TEMP/npm-publish-pkdiff` (failing if `diff2html` isn't then nested under
   `pkdiff`), write a `pkdiff` report against `<name>@latest` (`pkdiff`'s failures are ignored, as
   for a package not yet on npm, but a missing `pkdiff` fails), and upload the tarballs and
   reports as the `npm-publish-dry-run-<sha>` artifact.

The Sanitize step's changes outlast the job on a runner that is reused (self-hosted): it doesn't
restore `~/.yarnrc.yml`, remove the generated `.yarnrc-<random>.yml` from the checkout's parent
directory, or restore the lifecycle scripts it removed from the checkout's manifests.

## New packages

OIDC can publish only a package that is already on npm, with its trusted publisher configured, so
a package's first version can't come from this action. Instead, before the release that first
includes a package:

1. Publish an empty placeholder version, `0.0.0`, from a workstation, logged in to npm (`npm
   login`) as a user who can publish new packages in the package's scope:

   ```sh
   path/to/github-actions/npm-publish/scripts/publish-placeholder.sh packages/new-package
   ```

   The script takes one or more package directories. It reads each package's `name`,
   `description`, `license` and `repository`, and fails before publishing anything if a package
   is private, sets `publishConfig.access` to `"restricted"`, has a version on npm other than
   `0.0.0`, or has a `0.0.0` that isn't a placeholder. It looks packages up on npm logged in, so
   that a restricted package the user can read isn't taken for a new one. After confirmation, it
   publishes `<name>@0.0.0` with `--access public`, containing only `package.json` and a
   `README.md` that says it's a placeholder, and deprecates that version. A package whose only
   version on npm is a placeholder `0.0.0` is only deprecated, so if a run stops partway (for
   example, when a one-time password times out), running it again with the same arguments
   finishes the job. A package that fails doesn't stop the others; the script lists the failures
   at the end. It builds and publishes the placeholder in a new temporary directory, with a
   `package.json` of its own, so nothing from the repository runs, and no `.npmrc` applies other
   than the user's and the global one. Unlike the action's lookups, the script's run with the
   user's environment, so a proxy or a version manager's `npm` works as it does for `npm login`.

   A package that was unpublished from npm reads as never published. npm refuses to publish a
   version that was ever published, so the placeholder fails if that package once had `0.0.0`.
2. Within 2 days of the release, configure the package's trusted publisher (see
   [Trusted publishers](#trusted-publishers)).
3. Release as usual. The action publishes the release version with OIDC, with the `npm-tag`
   dist-tag. Until a version is published as `latest`, `latest` is the placeholder.

The action never publishes `0.0.0`, so the placeholder can't collide with a release. If a release
includes a package that isn't on npm yet, the action fails before publishing or packing anything,
and names the package. The action supports only public packages: it looks packages up without
logging in, so a restricted package reads as not on npm, and fails the same way.

## Trusted publishers

Each package's trusted publisher is configured on npmjs.com, in the package's settings, under
trusted publishing, as GitHub Actions with:

- the repository's organization (or user) and name;
- the file name of the workflow that runs: when the publish job is in a reusable workflow
  (`workflow_call`), npm checks the **calling** workflow's file name, not the reusable one's, and
  both workflows must grant `id-token: write`;
- the publish job's environment (for example `npm-publish`), if it has one.

The action publishes with `npm stage publish`, which a trusted publisher always allows, so its
other allowed actions can stay off. Each package's `repository.url` must match the repository
exactly.

npm requires a new trusted publisher configuration to publish successfully within 2 days, or the
configuration expires and must be deleted and created again. So configure a package's trusted
publisher shortly before a release that publishes it. Once one release has published through it,
the configuration doesn't expire. Then, optionally, under the package's publishing access, require
two-factor authentication and disallow tokens.

The action can't check a package's trusted publisher before publishing. If it is missing, wrong
or expired, the publish of that package fails, and the packages before it in the release have
already been staged. Staged versions don't go live until someone approves them on npm. Fix the
configuration and run the release again, and check which versions are staged before approving any.

## Differences from upstream

- As in upstream v8, there is no `npm-token` input: packages are published only with OIDC, and
  `dry-run` is required. Unlike upstream v8, a package that has never been published fails a dry
  run too, before anything is packed, and
  [`scripts/publish-placeholder.sh`](scripts/publish-placeholder.sh) publishes a placeholder for
  it (upstream leaves the first publish to a separate process).
- `staged-publish` and `provenance` are removed: OIDC publishes are always staged, with
  provenance for public repositories.
- No Slack notification: upstream posts an "awaiting deployment" Slack message; this port
  doesn't, so `slack-webhook-url`, `channel`, `subteam`, `username` and `icon-url` are removed.
- Publish commands are bash arrays, not strings split on spaces, and `npm view` and `pkdiff` get
  package names after `--`, so that a name starting with `-` isn't read as an option.
- The artifact has an explicit name, overwritten by a second dry run in the same workflow run.
- `pkdiff` and all of its dependencies are pinned, with integrity hashes, by a committed lockfile,
  `pkdiff/package-lock.json`, whose packages all resolve to `https://registry.npmjs.org`. Upstream
  installs `pkdiff` globally, so its dependencies resolve by version range at install time. It is
  installed with `npm ci` into a new directory, `$RUNNER_TEMP/npm-publish-pkdiff`, outside the
  repository, so no `.npmrc` in it applies, and outside the action's own directory; with
  `--ignore-scripts`; and with `--registry https://registry.npmjs.org`, without which
  `npm_config_registry` would redirect the lockfile's downloads (the integrity hashes would still be
  checked). To update the lockfile, run `npm install --ignore-scripts` in `pkdiff/`, whose `.npmrc`
  sets `install-strategy=shallow`: `pkdiff` reads `diff2html`'s files from its own `node_modules`.
  `npm ci` is run with `--install-strategy=shallow`, which keeps the lockfile's layout whatever
  `npm_config_install_strategy` the caller's job sets. `pkdiff/package.json` overrides `pkdiff`'s
  `minimist` from 0.2.1 to 0.2.4, which fixes a prototype-pollution advisory (GHSA-xvch-5gv4-984h);
  the override names `minimist@0.2.1`, so that `handlebars`'s `minimist` 1.2.8 isn't downgraded with
  it. `report.sh` runs that install's `pkdiff` by path, with `--registry
  https://registry.npmjs.org`, which it passes to the `npm pack` that downloads `<name>@latest`.
  `pkdiff` runs that `npm pack` under the system temporary directory, so `report.sh` runs it in a
  new private directory with an empty `package.json`, which is also its `TMPDIR`: npm loads the
  `.npmrc` next to the nearest `package.json` above its working directory, and one in `/tmp` could
  otherwise redirect the download. The lockfile doesn't change that download: `--registry` doesn't
  override a scope's registry (e.g. `npm_config_@scope:registry` set through `$GITHUB_ENV`), and
  `pkdiff` has no option that does, so for a scoped package the dry run's diff report can still be
  made against a tarball from another registry. The report is informational only: nothing is
  published from it.
- Tarballs go to `$RUNNER_TEMP/npm-publish-packages` rather than `/tmp`, so tarballs left by
  other jobs on a reused runner aren't reported or uploaded.
- An npm lookup error other than "not found" fails the action, so a registry outage can't make a
  version look unpublished, or a package look new.
- `npm view` is given `--registry https://registry.npmjs.org`, and for a scoped package
  `--@<scope>:registry=https://registry.npmjs.org` (which `--registry` doesn't override), so that
  `npm_config_*` variables set by the caller's job or through `$GITHUB_ENV`, such as
  `npm_config_registry`, or an `.npmrc`, can't redirect the lookups that decide what to publish.
  `npm view` also runs with nothing from the environment but `PATH`, with empty user and global
  configuration files, and in a new private directory with an empty `package.json` of its own,
  so that a proxy (`HTTPS_PROXY`, `https_proxy`, `npm_config_https_proxy`, ...) set by the
  caller's job, through `$GITHUB_ENV`, or in an `.npmrc` next to a `package.json` in a shared
  directory such as `/tmp` (npm loads that as project configuration) can't answer for the registry
  and make the action skip a version or fail a release as new. A runner that can reach the
  registry only through a proxy therefore fails the lookup, and with it the action.
- A single-package repository publishes only if its root isn't private and its version isn't on
  npm yet, so re-running a release doesn't fail on an existing version.
- Lifecycle scripts are removed from private workspaces too.
- `dry-run` is `true` if any package was packed, whatever order the packages were handled in.
- `publish.sh` runs directly in each workspace, not through `yarn workspaces foreach exec`, which
  puts the bins of the workspace and its dependencies first on `PATH`: a package declaring a
  `bash`, `jq`, `npm` or `yarn` bin would run in place of the real tool, with OIDC in its
  environment.
- Yarn packs and publishes as the root's version, `corepack yarn@<version>`, in every workspace, and
  a workspace other than the root that sets `packageManager` or `devEngines.packageManager` fails
  the action. Corepack runs the Yarn that the nearest `package.json` names, so a workspace naming
  Yarn 1 would get it: Yarn 1 has no `npm` command and runs `yarn npm publish` as the workspace's
  own `npm` script, with OIDC in its environment. Upstream checks the Yarn version
  only at the root.
- `YARN_*` variables are unset in any case, not just in upper case: Yarn matches their names
  case-insensitively, so `yarn_rc_filename=.yarnrc.yml` set through `$GITHUB_ENV` would load the
  repository's `.yarnrc.yml` and its plugins, and `yarn_npm_publish_registry` would redirect the
  publish. Only the exact names `YARN_IGNORE_PATH` and `YARN_RC_FILENAME` are kept, so a
  `YARN_NPM_AUTH_TOKEN` from the caller's job, which would interfere with OIDC, is unset too.
- `.corepack.env` is ignored: Corepack reads `COREPACK_*` variables from that file in the
  repository, and `COREPACK_ENABLE_UNSAFE_CUSTOM_URLS=1` there lets the `packageManager` field name
  any URL as the Yarn to download and run.
- Versions must be strict semantic versions (`MAJOR.MINOR.PATCH`, with optional prerelease and
  build metadata). A version with a `v` prefix, such as `v1.2.3`, fails the action. Upstream
  doesn't check versions.
- The action's steps set `BASH_ENV` and `ENV` to empty values, so that an earlier step can't make
  them run code through `$GITHUB_ENV`. The runner refuses `NODE_OPTIONS` from `$GITHUB_ENV`, so it
  can come only from the caller's own workflow, and the action leaves it alone.
- Package names, versions and workspace locations are validated (see Behavior), names and
  versions reach `xargs` NUL-separated rather than split on spaces and quotes, and Yarn's output
  while packing or publishing, which lists file names from the repository, is printed between
  `::stop-commands::` markers, so that no repository-controlled text is read as a workflow command.
  A non-npm `publishConfig.registry` is printed as JSON, on one line.
- The release pull request is looked up in its own step, so `GH_TOKEN` is not in the Publish
  step's environment.
- The generated Yarn configuration is passed to the action's own steps only. Upstream writes
  `YARN_RC_FILENAME` to `$GITHUB_ENV`, so every later Yarn command in the caller's job uses it too.

## Security

- No repository-controlled code runs from the sanitize step onward: no repository `.yarnrc.yml`,
  Yarn plugins, `yarnPath`, lifecycle scripts, `YARN_*` overrides, `.corepack.env`, package bins or
  a Yarn named by a workspace,
  and no `BASH_ENV` or `ENV` from earlier steps (the runner refuses `NODE_OPTIONS` from
  `$GITHUB_ENV`).
- Packages are published only to `https://registry.npmjs.org`, and looked up only there. `pkdiff`
  and its dependencies are installed from there too, at the versions and integrity hashes in
  `pkdiff/package-lock.json`, without install scripts; its diff report can follow a scope's
  registry (see above).
- Packages are published only with OIDC, staged, with provenance for public repositories. The
  action takes no token, and unsets `YARN_NPM_AUTH_TOKEN`. A package's first version is a
  placeholder published from a workstation by `scripts/publish-placeholder.sh` (see
  [New packages](#new-packages)), which builds it in a temporary directory, so no repository code
  runs there either.
- No manifest value is interpolated into a `run:` step, and none is printed where the runner could
  read it as a workflow command.

## Tests

`test/publish-modes.sh` tests mode selection with `yarn`, `corepack` and `npm` shims (the `yarn`
shim packs and publishes only through `corepack yarn@<the root's version>`, and the `npm` shim fails
unless `npm view` is pinned to `https://registry.npmjs.org`, with empty user and global
configuration files, no proxy or `npm_config_*` variable in its environment, and a working directory
with its own `package.json`), that `install-pkdiff.sh` runs `npm ci --ignore-scripts
--install-strategy=shallow --registry https://registry.npmjs.org` in a new directory and fails if
`diff2html` isn't nested under `pkdiff` afterwards, that `pkdiff/package-lock.json` is lockfile
version 3, nests `pkdiff`'s dependencies under it (`pkdiff` reads `diff2html`'s files from its own
`node_modules`), resolves every package to `https://registry.npmjs.org/` and has `pkdiff`'s
`minimist` at 0.2.4, that `report.sh` runs the installed `pkdiff`, passes it `--registry
https://registry.npmjs.org` and fails if it isn't installed, that an invalid or empty `dry-run`
fails, that a package that has never been published fails the action before anything is packed or
published, with `dry-run` `true` or `false`, before the OIDC check, and that every such package is
listed, that `dry-run: false` without OIDC fails before anything is published, that a
`YARN_NPM_AUTH_TOKEN` from the caller's job is unset before publishing, that invalid names and
versions fail without being read as workflow commands, that Yarn's output is wrapped in
`::stop-commands::`, and that a monorepo's workspaces are handled in Yarn's order and stop at the
first failure.
`test/publish-placeholder.sh` tests `scripts/publish-placeholder.sh` with an `npm` shim that keeps a
fake registry, shows restricted packages only to a logged-in user, and fails unless npm runs in a
directory with its own `package.json` and every command is pinned to `https://registry.npmjs.org`:
that new packages are published, with only the placeholder's fields and files, and deprecated; that
a package whose only version is a placeholder `0.0.0` is only deprecated; that a package with
another version (restricted ones included), a `0.0.0` that isn't a placeholder, a private or
`restricted` package, an invalid name, a duplicate, a lookup error, no login, a refusal or no stdin
fails before anything is done; and that a failed publish or deprecation doesn't stop the other
packages, is listed, and is finished by running the script again.
`test/environment-variables.sh` tests that `scripts/environment.sh` unsets every `YARN_*` variable,
in any case, `YARN_NPM_AUTH_TOKEN` included, except the action's own, and that real Corepack then
ignores a `.corepack.env` that allows a URL as the `packageManager`.
`.github/workflows/test_npm-publish.yml` runs all three, and runs the action with real Yarn against
fixture projects built by `test/make-fixture.sh`, whose packages to publish are on npm at versions
that are not (`@types/node@999.0.0`, `left-pad@999.0.0`): dry runs, a dry run that writes a `pkdiff`
report for a package on npm (with `npm_config_install_strategy=linked` set in `$GITHUB_ENV`),
failures for a package that has never been published (with `dry-run` `true` and `false`) and without
OIDC, a foreign registry, old Yarn, a workspace that names Yarn 1 through `packageManager` or
`devEngines.packageManager` (rejected by the sanitize step), an invalid or empty `dry-run` (rejected
before the sanitize step), a polyrepo, a project whose plugin, `yarnPath`, lifecycle scripts and
`bash`/`jq`/`npm`/`yarn` bins would write marker files, as would `BASH_ENV` set in `$GITHUB_ENV`,
that a dry run with `npm_config_registry` and a scope's registry set to an unreachable host in
`$GITHUB_ENV` still looks packages up on, and installs `pkdiff` from, `https://registry.npmjs.org`,
that `YARN_*` overrides such as `YARN_NPM_REGISTRY_SERVER`, and lowercase ones such as
`yarn_npm_publish_registry`, don't change the configuration the Publish step reads, that
`yarn_rc_filename` doesn't load the project's `.yarnrc.yml` and its plugin, and that
`YARN_RC_FILENAME` isn't set in the caller's later steps.
