# node-checkout-and-setup

For Yarn 4 projects: checks out the repository (unless the workspace is already a git repository),
sets up Node.js and Corepack, and runs `yarn --immutable`, retrying up to 5 times. Optionally
caches `node_modules`.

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
| `skip-install`             | `false`  | Check out and set up Node.js only. No Yarn command runs and no cache is used.                                                                     |
| `skip-allow-scripts`       | `false`  | Do not run `yarn allow-scripts` after restoring `node_modules` from the cache.                                                                    |

## Outputs

| Output                   | Description                                                                                    |
| ------------------------ | ---------------------------------------------------------------------------------------------- |
| `node-modules-cache-hit` | `true` if `node_modules` was restored or found in the cache, otherwise `false`.                |
| `skipped-setup`          | `true` if setup was skipped because the cache already holds `node_modules`, otherwise `false`. |
| `node-version`           | The Node.js version set up; empty if setup was skipped.                                        |

## Behavior

1. Get `.nvmrc`, `yarn.lock` and `package.json`, to find the Node.js version and cache paths:
   - If the workspace is not a git repository (has no `.git`), download `.nvmrc`, `yarn.lock` and
     `package.json` from the requested ref, as needed and unless already in the workspace: from
     `raw.githubusercontent.com` for a public repository, otherwise with `gh api` and the job
     token. `yarn.lock` is written to the workspace root, and the checkout overwrites it.
   - In a workspace that is already a git repository, nothing is downloaded: its files belong to
     the commit checked out, which may differ from `ref` or the triggering commit. Without
     `node-version`, the action fails there if there is no `.nvmrc`.
   - Without a root `package.json`, the cache paths fall back to `**/node_modules` (as when a
     download fails), and unless `skip-install`, the action fails at the check in step 3.
2. With `cache-node-modules` in a low-risk job, look up the cache key without downloading. On a
   hit, the job's purpose (warming the cache) is met and the remaining steps are skipped.
3. If the workspace is not a git repository, check out `ref` with `fetch-depth: 1` and
   `persist-credentials`. Otherwise leave the workspace as it is, and warn if `ref` (which then has
   no effect) or `persist-credentials: true` is given. Unless `skip-install`, fail if there is no
   root `yarn.lock` or `package.json`. Set up Node.js and run `corepack enable`.
4. Low-risk: restore `node_modules` from the cache. On a hit, run `yarn allow-scripts` if it is
   installed. On a miss, restore Yarn's download cache with `actions/setup-node` and install.
5. High-risk: install, with no cache.
6. With `cache-node-modules` and a cache miss, save `node_modules`.

The cache key is `node-modules-<os>-<arch>-<node version>-<hash of yarn.lock>`, as upstream. The
cached paths are `.yarn/install-state.gz`, `node_modules` and
`<workspace pattern>/node_modules`.

## Security

- High-risk jobs never read from or write to the Actions cache, so a cache poisoned by a
  pull-request run cannot reach a job with write tokens or publish credentials.
- `skip-install: true` runs no repository code beyond what Corepack needs to provision Yarn.
- When the action checks out, it leaves the job token out of `.git/config` unless
  `persist-credentials: true`. In a workspace already checked out, `.git/config` stays as the
  earlier checkout set it (`actions/checkout` persists the token by default).
