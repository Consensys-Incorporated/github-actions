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
   is private, sets `publishConfig.access` to `"restricted"`, has versions on npm but no `0.0.0`,
   or has a `0.0.0` that isn't a placeholder. It looks packages up on npm logged in, so that a
   restricted package the user can read isn't taken for a new one. It skips a package whose
   `0.0.0` is already on npm, so running it again with the same arguments finishes a run that
   stopped partway. After confirmation, it publishes `<name>@0.0.0` with `--access public`,
   containing only `package.json` and a `README.md` that says it's a placeholder. npm asks for
   two-factor authentication for each package if the account requires it for writes. A package
   that fails doesn't stop the others; the script lists the failures at the end. It builds the
   placeholder in a new temporary directory, with a `package.json` of its own, so nothing from the
   repository runs, and no `.npmrc` applies other than the user's and the global one. Unlike the
   action's lookups, the script's run with the user's environment, so a proxy or a version
   manager's `npm` works as it does for `npm login`.

   A new `0.0.0` can take a few minutes to appear on npm, and npm refuses to publish it again in
   the meantime: if a rerun fails that way, wait and run it again. The registry may also create a
   new package with a `0.0.0-stage` version marked as a stub, which stays. Neither the scripts nor
   the action count any `0.0.0-stage` as a version: until the placeholder is visible, the action
   fails a release of that package as never published.

   A package that was unpublished from npm reads as never published. npm refuses to publish a
   version that was ever published, so the placeholder fails if that package once had `0.0.0`.
2. Deprecate the placeholders, with the same arguments:

   ```sh
   path/to/github-actions/npm-publish/scripts/deprecate-placeholder.sh packages/new-package
   ```

   It deprecates each package's `0.0.0`, and its `0.0.0-stage` stub if there is one, in one write
   per package, so npm asks for two-factor authentication once per package. It skips a package
   whose placeholder is already deprecated, and lists a package whose `0.0.0` isn't on npm yet
   without stopping the others. If any package is listed, or fails, it exits with an error;
   running it again later finishes the job. It refuses a `0.0.0` that isn't a placeholder.
3. Within 2 days of the release, configure the package's trusted publisher with
   `scripts/configure-trusted-publisher.sh` (see [Trusted publishers](#trusted-publishers)).
4. Release as usual. The action publishes the release version with OIDC, with the `npm-tag`
   dist-tag. Until a version is published as `latest`, `latest` is the placeholder.

The action never publishes `0.0.0`, so the placeholder can't collide with a release. If a release
includes a package that isn't on npm yet, the action fails before publishing or packing anything,
and names the package. The action supports only public packages: it looks packages up without
logging in, so a restricted package reads as not on npm, and fails the same way.

## Trusted publishers

Each package's trusted publisher is configured on npm as GitHub Actions with:

- the repository's organization (or user) and name;
- the file name of the workflow that runs: when the publish job is in a reusable workflow
  (`workflow_call`), npm checks the **calling** workflow's file name, not the reusable one's, and
  both workflows must grant `id-token: write`;
- the publish job's environment (for example `npm-publish`), if it has one.

The action publishes with `npm stage publish`, which a trusted publisher always allows, so its
other allowed actions can stay off. Each package's `repository.url` must match the repository
exactly.

To configure it, run this from a workstation with npm 11.15.0 or later, logged in to npm (`npm
login`) with two-factor authentication enabled:

```sh
path/to/github-actions/npm-publish/scripts/configure-trusted-publisher.sh \
  --workflow release.yml --environment npm-publish packages/new-package
```

The script takes one or more package directories, the calling workflow's file name and the publish
job's environment, which it requires: configure a publish job without an environment by hand. It
reads the repository from each package's `repository.url`, and fails before configuring anything if
one isn't on GitHub, if the packages' repositories differ (case included), or if a package isn't on
npm yet. It warns if the workflow isn't in the repository's
`.github/workflows`. It skips a package whose configuration already matches and allows only staged
publishing, and lists one whose configuration differs, with its id, without changing it: npm allows
one configuration per package, so revoke that one first with `npm trust revoke <package> --id=<id>`.
After confirmation, it creates the rest with `npm trust github`, allowing only staged publishing, 2
seconds apart to avoid npm's rate limit. npm asks for two-factor authentication on the first, and
its page offers to skip it for the next 5 minutes, so the rest don't ask. A package that fails
doesn't stop the others; running the script again with the same arguments finishes the job. npm
doesn't say whether a configuration has expired, so the script skips an expired one that matches:
revoke it and run the script again. A configuration can also be made by hand on npmjs.com, in the
package's settings, under trusted publishing.

npm requires a new trusted publisher configuration to publish successfully within 2 days, or the
configuration expires and must be deleted and created again. So configure a package's trusted
publisher shortly before a release that publishes it. Once one release has published through it,
the configuration doesn't expire. Then, optionally, under the package's publishing access, require
two-factor authentication and disallow tokens.

The action can't check a package's trusted publisher before publishing. If it is missing, wrong
or expired, the publish of that package fails, and the packages before it in the release have
already been staged. Staged versions don't go live until someone approves them on npm. Fix the
configuration and run the release again, and check which versions are staged before approving any.

## Approving staged versions

Each published version is [staged](https://docs.npmjs.com/staged-publishing/) and goes live only
after a maintainer of the package approves it with two-factor authentication. On npmjs.com, open
**Staged Packages** in your account settings, select **Add to batch** on each version of the
release, and click **Approve (N)**. Alternatively, run `npm stage approve <stage-id>` for each
stage ID printed in the publish job's log.

## Security

- No repository-controlled code runs from the sanitize step onward: no repository `.yarnrc.yml`,
  Yarn plugins, `yarnPath`, lifecycle scripts, `YARN_*` overrides, `.corepack.env`, package bins or
  a Yarn named by a workspace,
  and no `BASH_ENV` or `ENV` from earlier steps (the runner refuses `NODE_OPTIONS` from
  `$GITHUB_ENV`).
- Packages are published only to `https://registry.npmjs.org`, and looked up only there. `pkdiff`
  and its dependencies are installed from there too, at the versions and integrity hashes in
  `pkdiff/package-lock.json`, without install scripts. The dry run's diff report is the exception:
  `--registry` doesn't override a scope's registry, so for a scoped package `pkdiff` can download
  `<name>@latest` from a registry the caller's job sets for that scope. Nothing is published from
  the report.
- Packages are published only with OIDC, staged, with provenance for public repositories. The
  action takes no token, and unsets `YARN_NPM_AUTH_TOKEN`. A package's first version is a
  placeholder published from a workstation by `scripts/publish-placeholder.sh` (see
  [New packages](#new-packages)), which builds it in a temporary directory, so no repository code
  runs there either.
- No manifest value is interpolated into a `run:` step, and none is printed where the runner could
  read it as a workflow command.

## Development

To update `pkdiff/package-lock.json`, run `npm install --ignore-scripts` in `pkdiff/`.
