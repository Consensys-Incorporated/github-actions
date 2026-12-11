# node-checkout-and-setup

For Yarn 4 and pnpm projects: checks out the repository (unless the workspace is already a git
repository), sets up Node.js and Corepack, and installs dependencies with `yarn --immutable` or
`pnpm install --frozen-lockfile`, retrying up to 5 times. Optionally caches `node_modules`.

The package manager comes from the `packageManager` field of the root `package.json`, which a job
that installs requires: `pnpm@<version>` selects pnpm and `yarn@<version>` selects Yarn. The value
must have an exact SemVer version and an optional `+<hash>`; URL specs are not supported. The usage
text of the shared [`detect-package-manager.sh`](../shared/scripts/detect-package-manager.sh) has
the rule. Unless `skip-install`, a missing field, a value that isn't a string, a bare `pnpm` or
`yarn`, a version that isn't exact, or any other package manager fails. Corepack installs the
version given there, so pnpm projects need no `pnpm/action-setup` step. For pnpm, the runner needs
[`yq`](https://github.com/mikefarah/yq) (as on GitHub-hosted runners) to read
`pnpm-workspace.yaml`. The action runs scripts from the repository's `shared/` directory, which
`uses: <owner>/github-actions/node-checkout-and-setup@<ref>` downloads with it; a copy of
`node-checkout-and-setup/` alone doesn't work.

**Breaking change:** a job that installs (`skip-install: false`, high-risk or not) now fails
without a valid `packageManager` field. Earlier versions installed such a project with Yarn. Add,
for example, `"packageManager": "yarn@4.19.0"` to the root `package.json`. `skip-install: true`
jobs are not affected.

**Breaking change:** with Yarn, a low-risk job that installs now fails if the `workspaces` field
of `package.json` is not an array of non-empty strings. Earlier versions also read the object form,
`{"packages": [...]}`; move its list up to `workspaces`.

Ported from
[`MetaMask/action-checkout-and-setup`](https://github.com/MetaMask/action-checkout-and-setup) v3.
Replaces [`MetaMask/action-retry-command`](https://github.com/MetaMask/action-retry-command).

## Usage

```yaml
jobs:
  prepare:
    runs-on: ubuntu-latest
    steps:
      - uses: Consensys-Incorporated/github-actions/node-checkout-and-setup@<sha> # <tag>
        with:
          is-high-risk-environment: false
          cache-node-modules: true

  test:
    needs: prepare
    runs-on: ubuntu-latest
    steps:
      - uses: Consensys-Incorporated/github-actions/node-checkout-and-setup@<sha> # <tag>
        with:
          is-high-risk-environment: false
      - run: yarn test

  publish:
    runs-on: ubuntu-latest
    permissions:
      contents: write
    steps:
      - uses: Consensys-Incorporated/github-actions/node-checkout-and-setup@<sha> # <tag>
        with:
          is-high-risk-environment: true
```

## Inputs

| Input                      | Default  | Description                                                                                                                                       |
| -------------------------- | -------- | ------------------------------------------------------------------------------------------------------------------------------------------------- |
| `is-high-risk-environment` |          | Required, `true` or `false`. Set `true` in any job that holds write tokens or publish credentials: no Actions cache is then read or written.      |
| `node-version`             | `.nvmrc` | `24`, `24.x`, `v24.13`, `v24.13.0` or `lts/*`. Resolved to the newest matching release. Required in a checked-out workspace without `.nvmrc`.     |
| `cache-node-modules`       | `false`  | Save `node_modules` to the cache after a fresh install. If the cache already has an entry for this lockfile, skip everything else. Low-risk only. |
| `force-setup`              | `false`  | With `cache-node-modules`, prepare the workspace even if the cache already has an entry.                                                          |
| `ref`                      | trigger  | Branch, tag or SHA to check out. No effect, with a warning, if the workspace is already a git repository.                                         |
| `persist-credentials`      | `false`  | Leave the job token in `.git/config`, for later steps that push with it. No effect, with a warning, if the workspace is already a git repository. |
| `skip-install`             | `false`  | Check out and set up Node.js only. No package manager command runs and no cache is used.                                                          |
| `skip-allow-scripts`       | `false`  | Do not run `yarn allow-scripts` after restoring `node_modules` from the cache. Yarn only.                                                         |

## Outputs

| Output                   | Description                                                                                    |
| ------------------------ | ---------------------------------------------------------------------------------------------- |
| `node-modules-cache-hit` | `true` if `node_modules` was restored or found in the cache, otherwise `false`.                |
| `skipped-setup`          | `true` if setup was skipped because the cache already holds `node_modules`, otherwise `false`. |
| `node-version`           | The Node.js version set up; empty if setup was skipped.                                        |

## Behavior

1. Get `.nvmrc`, `package.json`, the lockfile (`yarn.lock` or `pnpm-lock.yaml`) and, for pnpm,
   `pnpm-workspace.yaml`, to find the Node.js version, package manager, cache paths and cache key.
   The files other than `.nvmrc` are read only in a low-risk job that installs:
   - If the workspace is not a git repository (has no `.git`), download them from the requested
     ref, as needed and unless already in the workspace: from `raw.githubusercontent.com` for a
     public repository, otherwise with `gh api` and the job token. The lockfile and
     `pnpm-workspace.yaml` are written to the workspace root, where the cache key can hash them,
     and the checkout overwrites them. Each download is retried once, unless the file doesn't
     exist at the ref.
   - In a workspace that is already a git repository, nothing is downloaded: its files belong to
     the commit checked out, which may differ from `ref` or the triggering commit. Without
     `node-version`, the action fails there if there is no `.nvmrc`.
   - The action fails if the root `package.json` is missing or can't be downloaded, or if its
     `packageManager` is missing or invalid.
   - For pnpm, if `pnpm-workspace.yaml` can't be downloaded, the workspace patterns are not known:
     the cache paths fall back to every `node_modules` outside another `node_modules`
     (`**/node_modules`, `!**/node_modules/**/node_modules`), and there is no lookup in step 2.
2. With `cache-node-modules` in a low-risk job, look up the cache key without downloading. On a
   hit, the job's purpose (warming the cache) is met and the remaining steps are skipped.
3. If the workspace is not a git repository, check out `ref` with `fetch-depth: 1` and
   `persist-credentials`. Otherwise leave the workspace as it is, and warn if `ref` (which then has
   no effect) or `persist-credentials: true` is given. Unless `skip-install`, read the package
   manager from the checked-out `package.json`, and fail if there is no root `package.json`, if its
   `packageManager` is missing or invalid, or if there is no lockfile for that package manager.
   Set up Node.js and run `corepack enable`.
4. Low-risk: restore `node_modules` from the cache. On a hit, run `yarn allow-scripts` if it is
   installed (Yarn only). On a miss, restore Yarn's download cache or pnpm's store with
   `actions/setup-node` and install.
5. High-risk: install, with no cache.
6. With `cache-node-modules` and a cache miss, save `node_modules`.

The cache key is `node-modules-<os>-<arch>-<node version>-<hash>`. For Yarn the hash is of
`yarn.lock`, as upstream. For pnpm it is of `pnpm-lock.yaml` and `pnpm-workspace.yaml`, because
pnpm's build-script allowlist (`onlyBuiltDependencies` and the like) can be in
`pnpm-workspace.yaml` and is not in the lockfile.
The cached paths are `node_modules` and `<workspace pattern>/node_modules`, plus
`.yarn/install-state.gz` for Yarn. Yarn's workspace patterns come from the `workspaces` array of
`package.json`; pnpm's come from `pnpm-workspace.yaml`, without its negated patterns.

For pnpm, the cached `node_modules` holds the packages themselves (under `node_modules/.pnpm`), so
a restored workspace works without pnpm's store. pnpm runs the build scripts it allows during the
install, and their results are cached with `node_modules`; nothing runs again after a restore.
An allowlist in the `pnpm` field of `package.json` is not in the key: after changing it there,
also change `pnpm-lock.yaml` or `pnpm-workspace.yaml`, or the jobs keep the old cache.

## Security

- High-risk jobs never read from or write to the Actions cache, so a cache poisoned by a
  pull-request run cannot reach a job with write tokens or publish credentials.
- `skip-install: true` runs no repository code: it reads no `packageManager` and runs no package
  manager. `corepack enable` only installs Corepack's shims.
- When the action checks out, it leaves the job token out of `.git/config` unless
  `persist-credentials: true`. In a workspace already checked out, `.git/config` stays as the
  earlier checkout set it (`actions/checkout` persists the token by default).
