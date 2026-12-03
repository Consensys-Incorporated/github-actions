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

Migrating from an earlier version of this action: drop `head-ref` and `repo` from existing calls.

## Inputs

All inputs are optional and default to values from the `pull_request` event.

| Input         | Default                                         | Description                                                      |
| ------------- | ----------------------------------------------- | ---------------------------------------------------------------- |
| `base-branch` | `github.event.pull_request.base.ref`            | The branch the pull request targets.                             |
| `labels`      | `toJSON(github.event.pull_request.labels)`      | The pull request labels as JSON.                                 |
| `pr-number`   | `github.event.pull_request.number`              | The pull request number that changelog entries must link.        |

## What is checked

The workflow's repository is checked out at `refs/pull/<number>/head` (the event's pull request
number) into `target-repo/` with full history, and compared with the merge base of
`origin/<base-branch>`. GitHub mirrors every pull request's head into the base repository under
that ref, so this works for pull requests from forks too. Before any checkout, the action fails
if the event is not `pull_request`, if the event has no pull request number, if `pr-number` is
not a number, or if `base-branch` is empty.

**Monorepo** (root `package.json` has a `workspaces` array): each changed file is mapped to a
package through the workspace patterns that contain `*`: the package directory is the prefix
before the `*` plus the next path segment, so only patterns of the form `<root>/*` are
supported. A file that maps to a directory with no `package.json` at either the pull request
head or the merge base (as with a `packages/*/*` pattern) fails the check. Ignored: files under
`.github/workflows/`, files outside any package, private packages, packages whose `package.json`
the pull request deletes, `*.test.*` and `*.spec.*` files, `__tests__/` and `/docs/` paths, and
`CHANGELOG.md` files. A change to a package's own `package.json` (not a nested one) is ignored
if only its `version` changed, only its `devDependencies` changed (with or without a version
change), or the version went down (a revert). If its version went up along with other changes,
the package's changelog section for the new version is checked instead of `Unreleased`; that
section must exist. Every changed package is checked and every failure reported.

**Single package** (no `workspaces`): the root `CHANGELOG.md`'s `Unreleased` section must link
the pull request.

The `devDependencies` block is taken to end at the first line of the diff (unchanged, removed or
added) starting with `}` that follows a `"devDependencies":` line, and to start at the last
`"devDependencies":` line before that.

## Implementation

The check script is `scripts/check-changelog.ts`. The action runs `dist/check-changelog.js`, an
unminified esbuild bundle of the script and the code it uses from its dependencies: `semver` and
`@metamask/auto-changelog`'s `parseChangelog` (`dist/parse-changelog.js` and the modules it
imports). The build resolves `@metamask/auto-changelog` to that module instead of the package's
index, so the bundle contains none of the package's CLI dependencies (`@yarnpkg/core`, Octokit,
execa, yargs). Nothing is installed at run time; all dependencies are devDependencies, used only
to build, typecheck and test. The bundled packages' licenses are in `dist/LICENSES.txt`, written
by the same build. The build fails if the bundle imports anything but `node:` built-ins at run
time: esbuild leaves an import it can't resolve in the bundle without a warning, and the action
has no `node_modules` to load it from.

## Security

The action installs nothing at run time: it runs the committed bundle (see
[Implementation](#implementation)), built from the pinned dependencies in `package-lock.json`. It
reads, but never runs, code from the pull request. Use it in `pull_request`
workflows with a read-only token, never from `pull_request_target`. The content of a pull request
from a fork reaches the script, so it is untrusted: this is why the script stops workflow
commands, refuses symbolic links, lists changed files NUL-separated (`git diff -z`), and the
checkout does not persist credentials. The runner does not process workflow commands in the check
script's output, so text from the pull request can't add annotations or change the step's
environment. The script does not read files through symbolic links, so a pull request can't make
it show the contents of other files on the runner.

## Development

```sh
cd check-changelog
npm ci --ignore-scripts
npm run typecheck
npm test              # unit tests of the package.json diff analysis
npm run build         # rebuilds dist/check-changelog.js and dist/LICENSES.txt
test/fixtures.sh      # end-to-end runs of dist/check-changelog.js against fixture git repositories
```

After changing the script or a dependency, run `npm run build` and commit `dist/`. CI rebuilds
the bundle and fails if `dist/` differs from what is committed. The build empties `dist/` first,
so a committed file that the build doesn't write also fails the check. The fixture tests run the bundle,
which is what the action ships; `SCRIPT="$PWD/scripts/check-changelog.ts" test/fixtures.sh` runs
them against the source instead. The unit tests run against the source.
