# check-changelog

On a pull request, fails if a public workspace package has user-facing changes but its
`CHANGELOG.md` has no entry linking the pull request. The `no-changelog` label skips the check.

Changelogs must follow [Keep a Changelog](https://keepachangelog.com/) as parsed by
[`@metamask/auto-changelog`](https://github.com/MetaMask/auto-changelog), with entries linking
pull requests as `([#123](https://github.com/<owner>/<repo>/pull/123))`.

Ported from `MetaMask/github-tools/.github/actions/check-changelog` v1.

## Usage

```yaml
on:
  pull_request:
    types: [opened, synchronize, labeled, unlabeled]

jobs:
  check-changelog:
    runs-on: ubuntu-latest
    permissions:
      contents: read
    steps:
      - uses: Consensys-Incorporated/github-actions/check-changelog@<sha> # <tag>
```

The action fails on any event other than `pull_request`. Don't call it from
`pull_request_target`: that event runs with a write token and secrets, and this action reads the
pull request's content.

When migrating from an earlier version, drop `head-ref` and `repo` from existing calls.

**Breaking change:** add a `packageManager` field to the root `package.json` (see
[What is checked](#what-is-checked)). The field is read from the pull request's head, so a pull
request opened before the field was added keeps failing until its branch is updated.

**Breaking change:** workspace patterns may only be directory paths (`tools/cli`) or directory
paths followed by `/*` (`packages/*`), either optionally starting with `!` (see
[What is checked](#what-is-checked)). Replace `**` and other glob syntax: for example,
`packages/**` with `packages/*` plus a `<dir>/*` pattern for each directory of nested packages,
and an exclusion such as `!**/test/**` with a `!` pattern for each directory to exclude. Like the
`packageManager` field, the patterns are read from the pull request's head, so an open pull request
fails until its branch is updated.

**Breaking change:** with Yarn, the root `package.json`'s `workspaces` field must be an array of
strings. The object form, `"workspaces": {"packages": [...]}`, used to be ignored (the repository
was checked as a single package) and now fails the check: use `"workspaces": [...]`.

## Inputs

All inputs are optional and default to values from the `pull_request` event.

| Input         | Default                                    | Description                                               |
| ------------- | ------------------------------------------ | --------------------------------------------------------- |
| `base-branch` | `github.event.pull_request.base.ref`       | The branch the pull request targets.                      |
| `labels`      | `toJSON(github.event.pull_request.labels)` | The pull request's labels, as JSON.                       |
| `pr-number`   | `github.event.pull_request.number`         | The pull request number that changelog entries must link. |

## What is checked

Before any checkout, the action fails if the event is not `pull_request` or has no pull request
number, if `pr-number` is not a number, or if `base-branch` is empty.

The workflow's repository is checked out at `refs/pull/<number>/head` (the event's pull request
number) into `target-repo/` with full history, and compared with the merge base of
`origin/<base-branch>`. GitHub mirrors every pull request's head into the base repository under
that ref, so this works for pull requests from forks too.

The package manager comes from the `packageManager` field of the root `package.json`, which is
required: `pnpm@<version>` is pnpm and `yarn@<version>` is Yarn. The value must be
`<name>@<version>` with an exact SemVer version, optionally followed by `+<hash>`, such as
`pnpm@12.26.0` or `yarn@4.19.0+sha512.…`; URL specs are not supported. The check fails if the
field is missing or isn't a string, if it has no exact version (a bare `pnpm`, `pnpm@12` or a
range), or if it names any other package manager, such as `npm@…`. The workspace patterns come
from:

- **pnpm:** the `packages` list in `pnpm-workspace.yaml`. A missing file, a file with no
  `packages` key (only settings or a catalog), or `packages: []` means a single package. The root
  `package.json`'s `workspaces` field is ignored, as pnpm ignores it.
- **Yarn:** the root `package.json`'s `workspaces` field, which must be an array of strings if
  present. No `workspaces` field, or an empty array, means a single package. The object form
  (`"workspaces": {"packages": [...]}`) and any other value fail the check.
  `pnpm-workspace.yaml` is ignored.

**Monorepo** (the workspace patterns match at least one package):

- The workspace packages are the directories that have a `package.json` at the pull request head
  (or one the pull request deletes) and that the patterns match. The repository root and
  directories under `node_modules/` are never packages. pnpm's other manifest formats,
  `package.yaml` and `package.json5`, are not read.
  - A pattern is either a directory path, such as `tools/cli`, which matches only that
    directory, or a directory path followed by `/*`, such as `packages/*`, which matches the
    directories directly under it whose names don't start with `.`. List nested packages with a
    pattern of their own: `packages/group/*` for `packages/group/foo`.
  - Either form may start with `!` to exclude directories, wherever it is in the list. `!<dir>/*`
    excludes every directory directly under `<dir>`, including one whose name starts with `.`
    that another pattern lists by its exact path: `!packages/*` excludes `packages/.hidden`.
  - Any other pattern fails the check, naming the pattern: `**`, a `*` without a directory path
    before it (`*`, `!*`, `./*`), a `*` that is not the whole last segment (`packages/*/src`,
    `packages/foo-*`), other glob syntax (`?`, `[...]`, `{...}`, `(...)`, `\`, a `!` anywhere
    but at the start), a leading `/`, and empty, `.` or `..` segments. A leading `./` and
    trailing slashes are allowed.
  - No directory is excluded by default: `packages/*` matches `packages/test`.
- Each changed file belongs to the deepest package that contains it: with packages at
  `packages/group` and `packages/group/foo`, a change in `packages/group/foo` needs an entry only
  in `packages/group/foo/CHANGELOG.md`. If the pull request deletes
  `packages/group/foo/package.json` but files remain there, those files belong to
  `packages/group`.
- Ignored: files under `.github/workflows/`, files outside any package, private packages, packages
  whose `package.json` the pull request deletes, `*.test.*` and `*.spec.*` files, `__tests__/` and
  `/docs/` paths, `CHANGELOG.md` files, and lockfiles (`pnpm-lock.yaml`, `yarn.lock`,
  `package-lock.json`, `npm-shrinkwrap.json` and `bun.lock`) inside a package, as with pnpm's
  `shared-workspace-lockfile=false`.
- A change to a package's own `package.json` (not a nested one) is ignored if only its `version`
  changed, only its `devDependencies` changed (with or without a version change), or the version
  went down (a revert).
- If its version went up along with other changes, the package's changelog section for the new
  version is checked instead of `Unreleased`; that section must exist.
- Every changed package is checked and every failure reported.

**Single package** (no workspace patterns, or patterns that name only the root, such as
`packages: ['.']`): the root `CHANGELOG.md`'s `Unreleased` section must link the pull request.
Other patterns that match no package fail the check.

The supported patterns match the directories they match in Yarn 4, and in pnpm except for one
case: pnpm doesn't let `!<dir>/*` exclude a directory whose name starts with `.` and that another
pattern lists by its exact path, while this check excludes it. Unlike Yarn, the check doesn't
follow nested workspaces: a `workspaces` field in a package's own `package.json` is not read.
Yarn 1 was not checked.

A change to a `catalog:` entry in `pnpm-workspace.yaml`, or to Yarn `resolutions`, changes what a
package's dependencies resolve to without changing a file in the package, so it needs no changelog
entry.

In the `package.json` diff, the `devDependencies` block starts at a `"devDependencies":` line and
ends at the first following line (unchanged, removed or added) that starts with `}`. If several
`"devDependencies":` lines precede that `}`, the block starts at the last of them.

## Implementation

The check script is `scripts/check-changelog.ts`, and `scripts/workspaces.ts` finds the workspace
packages. The action runs `dist/check-changelog.js`, an unminified esbuild bundle of the scripts
with `semver`, `yaml` (to read `pnpm-workspace.yaml`) and `@metamask/auto-changelog`'s
`parseChangelog` (without the package's CLI dependencies). The bundled packages' licenses are in
`dist/LICENSES.txt`.

Nothing is installed at run time; all dependencies are devDependencies, used only to build,
typecheck and test. The build fails if the bundle imports anything but `node:` built-ins, since
esbuild leaves an unresolvable import in place without a warning and the action has no
`node_modules` to load it from. It also fails if the bundle calls `require()`, which throws in an
ESM bundle; the build turns a dependency's `require()` of a Node.js built-in (as in `yaml`) into an
import.

## Security

- The action installs nothing at run time: it runs the committed bundle (see
  [Implementation](#implementation)), built from the pinned dependencies in `package-lock.json`.
- It reads, but never runs, code from the pull request. Use it in `pull_request` workflows with a
  read-only token, never from `pull_request_target`.
- The content of a pull request from a fork reaches the script, so it is treated as untrusted:
  - The script stops workflow commands, so the runner does not process them in its output, and
    text from the pull request can't add annotations or change the step's environment.
  - It does not read files through symbolic links, so a pull request can't make it show the
    contents of other files on the runner.
  - It lists changed files NUL-separated (`git diff -z`).
  - The checkout does not persist credentials.

## Development

```sh
cd check-changelog
npm ci --ignore-scripts
npm run typecheck
npm test              # unit tests of the package.json diff analysis and the workspace matching
npm run build         # rebuilds dist/check-changelog.js and dist/LICENSES.txt
test/fixtures.sh      # end-to-end runs of dist/check-changelog.js against fixture git repositories
```

After changing the script or a dependency, run `npm run build` and commit `dist/`. CI rebuilds the
bundle and fails if `dist/` differs from what is committed. The build empties `dist/` first, so a
committed file that the build doesn't write also fails the check.

The unit tests run against the source. The fixture tests run the bundle, which is what the action
ships; `SCRIPT="$PWD/scripts/check-changelog.ts" test/fixtures.sh` runs them against the source
instead.
