# npm-publish

Publishes every public workspace package whose current version is not on npm yet. Run it in a job
that has already checked out the release commit and restored its build output.

- Publishes only with OIDC ([npm trusted publishing](https://docs.npmjs.com/trusted-publishers)):
  staged, with provenance for public repositories. There is no token input.
- Every package to publish must already be on npm, with its trusted publisher configured. If a
  package isn't on npm, the action fails before publishing or packing anything (see
  [New packages](#new-packages)). It can't check trusted publishers in advance (see
  [Trusted publishers](#trusted-publishers)).
- With `dry-run: true`, it packs the packages instead and reports a diff against the latest
  published version.
- The repository cannot run code while publishing.

Requires Yarn 4.16 or later. The dry run's `pkdiff` report needs npm 7 or later (Node 16 and
later).

Ported from [`MetaMask/action-npm-publish`](https://github.com/MetaMask/action-npm-publish) v7
(MIT; see [NOTICE](NOTICE)), with the OIDC-only publishing of its v8.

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

- The dry-run job deliberately has no `id-token: write`: it runs before the environment's
  approval, and an OIDC token can be exchanged at npm for a publish credential.
- The workflow file name and the publish job's environment must match each package's trusted
  publisher on npm (see [Trusted publishers](#trusted-publishers)).
- Nothing from the repository may run in the publish job before this action. Code that runs
  earlier can make the action's steps run it again, through `$GITHUB_PATH` (which the action can't
  undo), the Corepack cache, or files left in the checkout. Hence `skip-install: true`:
  `yarn install` would run Yarn plugins and allowed dependency scripts with OIDC available.
- Build in another job and restore the build output as an artifact. Packing and publishing need
  only the committed `yarn.lock`, not `node_modules`.

## Inputs

| Input     | Default  | Description                                                               |
| --------- | -------- | ------------------------------------------------------------------------- |
| `dry-run` |          | Required. `true`: pack instead of publishing. `false`: publish with OIDC. |
| `npm-tag` | `latest` | The dist-tag. Must not be empty.                                          |

Any `dry-run` value other than `true` or `false`, including none, fails the action before anything
else runs. With `dry-run: false`, a job without `id-token: write` fails instead of packing.

## Outputs

| Output    | Description                                                                 |
| --------- | --------------------------------------------------------------------------- |
| `dry-run` | `true` if any package was packed: a dry run that found packages to publish. |

## Behavior

1. **Sanitize** (`scripts/sanitize.sh`), before any Yarn command:
   - ignore the repository's Yarn configuration, `yarnPath`, plugins, `YARN_*` variables and
     `.corepack.env`, delete `~/.yarnrc.yml`, and use a minimal generated configuration for the
     action's Yarn steps (`enableScripts: false`, the npm registry only, no plugins);
   - fail if a package's `publishConfig.registry` is not `https://registry.npmjs.org`, or if a
     workspace other than the root sets `packageManager` or `devEngines.packageManager`;
   - delete `prepublish`, `prepublishOnly`, `prepack` and `postpack` scripts from every
     workspace, so they don't run.
2. **Find the release pull request**: log the pull request that merged the commit. This is a
   separate step so that the Publish step doesn't hold the job's `GITHUB_TOKEN`.
3. **Publish** (`scripts/main.sh`, `publish.sh`):
   - Require Yarn ≥ 4.16.
   - Find the public workspaces whose `name@version` is not on npm, skipping `0.0.0`. In a
     single-package repository, that is the root unless it's private.
   - If any of them has no version on npm at all, fail before publishing or packing anything,
     listing every such package. This applies to `dry-run: true` too.
   - With `dry-run: false`, fail if OIDC isn't available.
   - For each package, in `yarn workspaces list` order, run `scripts/publish.sh` in its
     directory, stopping at the first failure. It runs the root's Yarn version as
     `corepack yarn@<version>`: with `dry-run: true` it packs; with `dry-run: false` it runs
     `yarn npm publish --tag <tag> --staged`, plus `--provenance` for a public repository.
   - Fail on an npm lookup error other than "not found", a package name that isn't a valid npm
     name, a version that isn't a strict semantic version (`v1.2.3` fails), or a workspace location
     with a control character.
4. **Dry run**: log each tarball's SHA-1 and integrity to the step summary, write a `pkdiff`
   report against `<name>@latest` (a failed report, as for a package not yet on npm, is ignored),
   and upload the tarballs and reports as the `npm-publish-dry-run-<sha>` artifact.

On a reused (self-hosted) runner, the Sanitize step's changes outlast the job: it doesn't restore
`~/.yarnrc.yml` or the lifecycle scripts it removed from the checkout's manifests, or remove the
generated `.yarnrc-<random>.yml` from the checkout's parent directory.

## New packages

OIDC can publish only a package that is already on npm with its trusted publisher configured, so
this action can't publish a package's first version. Before the release that first includes a
package, run these scripts from a local clone of this repository on a workstation (not in CI),
logged in to npm (`npm login`). They need `jq`, and run your own npm, with its login, proxy and
configuration, but from a temporary directory, so a project `.npmrc` doesn't apply. Each takes one
or more package directories, asks for confirmation, and can be rerun with the same arguments to
finish a partial run. Run a script with `--help` for its exact checks.

1. Publish an empty placeholder version, `0.0.0`, as a user who can publish new packages in the
   package's scope:

   ```sh
   path/to/github-actions/npm-publish/scripts/publish-placeholder.sh packages/new-package
   ```

   The placeholder contains only `package.json` and a `README.md` that says it's a placeholder,
   and is published with `--access public`. Nothing from the repository runs. npm asks for
   two-factor authentication for each package if the account requires it for writes.

   - A new `0.0.0` can take a few minutes to appear on npm, and npm refuses to publish it again
     meanwhile: if a rerun fails that way, wait and retry.
   - The registry may also create a `0.0.0-stage` version marked as a stub, which stays. Neither
     the scripts nor the action count it as a version, so until the placeholder is visible, the
     action fails a release of that package as never published.
   - An unpublished package reads as never published. npm refuses to republish any version that
     was ever published, so the placeholder fails if the package once had `0.0.0`.

2. Deprecate the placeholders, with the same arguments, once they are on npm, as a user who can
   deprecate the packages:

   ```sh
   path/to/github-actions/npm-publish/scripts/deprecate-placeholder.sh packages/new-package
   ```

   This also deprecates any `0.0.0-stage` stub. npm asks for two-factor authentication once per
   package if the account requires it for writes. A package whose `0.0.0` isn't on npm yet is
   listed and the script exits with an error: rerun it later.

3. No more than 2 days before the release, configure each package's trusted publisher with
   `configure-trusted-publisher.sh` (see [Trusted publishers](#trusted-publishers)).
4. Release as usual. The action publishes the release version with OIDC under the `npm-tag`
   dist-tag. Until a version is published as `latest`, `latest` is the placeholder.

The action never publishes `0.0.0`, so the placeholder can't collide with a release. If a release
includes a package not yet on npm, the action fails before publishing or packing anything and
names the package. Only public packages are supported: the action looks packages up without
logging in, so a restricted package reads as not on npm and fails the same way.

## Trusted publishers

Each package's trusted publisher is configured on npm as GitHub Actions with:

- the repository's organization (or user) and name, which each package's `repository.url` must
  match exactly;
- the file name of the workflow that runs. When the publish job is in a reusable workflow
  (`workflow_call`), npm checks the **calling** workflow's file name, not the reusable one's, and
  both workflows must grant `id-token: write`;
- the publish job's environment (for example `npm-publish`), if it has one.

The action publishes staged (`yarn npm publish --staged`), which a trusted publisher always
allows, so the trusted publisher's other allowed actions can stay off.

To configure it, run this from a workstation with npm 11.15.0 or later, logged in to npm
(`npm login`) as a user who can change the packages' settings, with two-factor authentication
enabled:

```sh
path/to/github-actions/npm-publish/scripts/configure-trusted-publisher.sh \
  --workflow release.yml --environment npm-publish packages/new-package
```

- The script reads the repository from each package's `repository.url` and allows only staged
  publishing. `--environment` is required: configure a publish job without an environment by hand,
  on npmjs.com under trusted publishing in the package's settings.
- npm asks for two-factor authentication on the first package; its page offers to skip it for the
  next 5 minutes, so the rest don't ask.
- npm allows one configuration per package. The script skips one that already matches, and lists
  one that differs, with its id, without changing it: revoke that one with
  `npm trust revoke <package> --id=<id>` and rerun the script.
- npm doesn't report whether a configuration has expired, so the script also skips an expired one
  that matches: revoke it and rerun the script.

A new configuration expires unless it publishes successfully within 2 days; it must then be
deleted and created again. So configure it shortly before the release that publishes the package.
Once a release has published through it, it doesn't expire. Then, optionally, require two-factor
authentication and disallow tokens under the package's publishing access.

The action can't check a trusted publisher before publishing. If it is missing, wrong or expired,
that package's publish fails, and the packages before it in the release are already staged. Staged
versions don't go live until approved on npm. Fix the configuration, run the release again, and
check which versions are staged before approving any.

## Approving staged versions

Each published version is [staged](https://docs.npmjs.com/staged-publishing/) and goes live only
after a maintainer of the package approves it with two-factor authentication:

- On npmjs.com, open **Staged Packages** in your account settings, select **Add to batch** on each
  version of the release, and click **Approve (N)**.
- Or run `npm stage approve <stage-id>` for each stage ID printed in the publish job's log.

## Security

- No repository-controlled code runs from the sanitize step onward: no repository `.yarnrc.yml`,
  Yarn plugins, `yarnPath`, lifecycle scripts, `YARN_*` overrides, `.corepack.env`, package bins or
  a Yarn named by a workspace, and no `BASH_ENV` or `ENV` from earlier steps (the runner refuses
  `NODE_OPTIONS` from `$GITHUB_ENV`).
- Packages are published to, and looked up at, only `https://registry.npmjs.org`. `pkdiff` and its
  dependencies are installed from there too, at the versions and integrity hashes in
  `pkdiff/package-lock.json`, without install scripts.
- Exception: `--registry` doesn't override a scope's registry, so for a scoped package `pkdiff` can
  download `<name>@latest` for the diff report from a registry the caller's job sets for that
  scope. Nothing is published from the report.
- Packages are published only with OIDC, staged, with provenance for public repositories. The
  action takes no token and unsets `YARN_NPM_AUTH_TOKEN`.
- A package's first version is a placeholder published from a workstation by
  `scripts/publish-placeholder.sh` (see [New packages](#new-packages)), which builds it in a
  temporary directory, so no repository code runs there either.
- No manifest value is interpolated into a `run:` step, or printed where the runner could read it
  as a workflow command.

## Development

To update `pkdiff/package-lock.json`, run `npm install --ignore-scripts` in `pkdiff/`.
