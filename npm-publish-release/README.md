# npm-publish-release

For a release commit, creates the GitHub release `v<root version>` with notes from the changelog.
Works with Yarn and pnpm projects, single packages and workspaces.

- **Single package**: the notes are the root changelog's section for the version.
- **Monorepo** with independently versioned packages: decides which packages are in the release,
  builds the notes from each one's changelog section, and pushes a `<name>@<version>` tag per
  released package.

Publishing to npm is a separate action, [`npm-publish`](../npm-publish).

Ported from [`MetaMask/action-publish-release`](https://github.com/MetaMask/action-publish-release)
v3 (MIT; see [NOTICE](NOTICE)), in bash and jq: no `dist/`, no `package.json`, nothing installed
at run time.

## Usage

- Run it after checking out the commit the workflow runs on (`github.sha`), in a job with
  `contents: write`.
- The release targets the release commit (`release-commit`, by default `github.sha`) and the tags
  go on `HEAD`, so the action fails before creating anything if they differ.
- It needs only bash 5 or later, jq 1.7 or later, git, `gh` and openssl, and for pnpm projects
  with a `pnpm-workspace.yaml` [mikefarah yq](https://github.com/mikefarah/yq) v4. GitHub-hosted
  runners from ubuntu-24.04 on provide all of them; no Node.js or install. The action does not
  install them, and fails at its first step if bash or jq is older, or if yq is missing or is
  another yq. On a self-hosted macOS runner, `/bin/bash` is 3.2: put a newer bash first on
  `PATH`.
- Nothing from the repository may run earlier in the job: no install, build or repository script.
  While the job holds a `contents: write` token, such code could change what later steps run
  (through `$GITHUB_ENV` or `$GITHUB_PATH`) or the files this action reads. Build and publish in
  other jobs.
- The action runs scripts from the repository's `shared/` directory, which
  `uses: <owner>/github-actions/npm-publish-release@<ref>` downloads with it. A copy of
  `npm-publish-release/` alone doesn't work.
- **Breaking change:** the root `package.json` must have a `packageManager` field, such as
  `"packageManager": "yarn@4.19.0"` or `"packageManager": "pnpm@12.26.0"`. Earlier versions
  released a project without one as Yarn; now the action fails there (see
  [Behavior](#behavior)).
- **Breaking change:** workspace patterns may only be exact paths and `<dir>/*`, each optionally
  with a leading `!`. To migrate, replace `**` and other globs with a `<dir>/*` per directory
  level that holds packages, or with exact paths: `packages/**` becomes, for example,
  `packages/*` and `packages/nested/*`.
- **Breaking change:** the action needs bash 5 and jq 1.7 or later. ubuntu-22.04 has jq 1.6 and
  is not supported: run the job on `ubuntu-24.04` or `ubuntu-latest`, or install a newer jq
  before the action.
- **Breaking change:** with Yarn, `workspaces` must be an array, such as
  `"workspaces": ["packages/*"]`. To migrate from `"workspaces": {"packages": [...]}`, move the
  list up to `workspaces`.

```yaml
jobs:
  publish-release:
    runs-on: ubuntu-latest
    permissions:
      contents: write
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7
        with:
          persist-credentials: false
      - uses: Consensys-Incorporated/github-actions/npm-publish-release@<sha> # <tag>
        env:
          GITHUB_TOKEN: ${{ secrets.GITHUB_TOKEN }}
```

It uses `env.GITHUB_TOKEN` if set, otherwise `github.token`.

## Inputs

| Input            | Default      | Description                                                        |
| ---------------- | ------------ | ------------------------------------------------------------------ |
| `release-commit` | `github.sha` | The full SHA of the commit to release. `HEAD` must be this commit. |

## Outputs

| Output            | Description                        |
| ----------------- | ---------------------------------- |
| `release-version` | The root `package.json` `version`. |

The release notes are also exported to later steps of the job as the `RELEASE_NOTES` environment
variable. Linux does not start a process with an environment value over 128 KiB, so the action
fails before creating anything if the notes exceed 131,057 bytes.

## Behavior

The action reads the working tree at the repository root, but releases `HEAD`. It fails before
creating anything unless:

- every file it reads (`package.json` files, changelogs, `release.config.json`,
  `pnpm-workspace.yaml`) is a regular file committed at `HEAD`, with no staged or unstaged changes;
- in a monorepo, every `package.json` committed at `HEAD` is present in the working tree;
- no file in the index is marked skip-worktree (as a sparse checkout does) or assume-unchanged,
  since `git diff` would then not show how the working tree differs from `HEAD`.

Steps:

1. Read the root `package.json`: `version` (must be valid SemVer) and `repository.url` (must be
   `https:` or `git+https:`). Its `packageManager` field, which is required, names the package
   manager: `pnpm@<version>` for pnpm, `yarn@<version>` for Yarn. The value must have an exact
   SemVer version and an optional `+<hash>`; URL specs are not supported. The usage text of the
   shared [`detect-package-manager.sh`](../shared/scripts/detect-package-manager.sh) has the
   rule. A missing field, a value that isn't a string, a bare `pnpm` or `yarn`, a version that
   isn't exact, or any other package manager fails.
2. Decide between a single package and a monorepo, and list the workspaces, without running the
   package manager:
   - **Yarn**: a monorepo if the root `package.json` has a `workspaces` field, which must be an
     array of patterns; the object form, `{"packages": [...]}`, fails. Workspaces are listed root
     first, as `yarn workspaces list` does. Nested workspaces are followed, and their
     `workspaces` fields must be arrays too.
   - **pnpm**: a monorepo if the root `pnpm-workspace.yaml` has a non-empty `packages` list. No
     file, no `packages` (for example a file with only settings or a catalog), `packages: []`, or
     a list with only `.` and `!` patterns means a single package. Only that file is read, with
     yq: `workspaces` fields, in the root `package.json` or in packages, are ignored, as pnpm
     ignores them. A workspace needs a `package.json`: `package.yaml` and `package.json5` are not
     read. Workspaces are listed root first, then sorted.
   - Patterns, in either file, may only be an exact path (`tools/cli`) or a path whose last
     segment is `*` (`packages/*`, one level: not names that start with `.`, nor `node_modules`,
     and for pnpm not `bower_components` or symbolic links), each optionally with a leading `!`,
     which excludes what it matches wherever it is in the list. Any other pattern fails, naming
     it: `**`, `*` elsewhere or as part of a name (`*/cli`, `packages/*/src`, `packages/a*`),
     `?`, braces, brackets, `..`.
   - Both are implemented in the shared [`workspaces.sh`](../shared/scripts/workspaces.sh), whose
     usage text has the details.
3. **Single package**: the notes are the body of the `## [<version>]` section of `CHANGELOG.md`,
   which must exist and be non-empty.
4. **Monorepo**: `release.config.json` must contain `{"versioningStrategy": "independent"}`;
   fixed versioning is not supported. A root `CHANGELOG.md` is not read.
   - A workspace is released if it is not private, its version is not `0.0.0`, and the tag
     `<name>@<version>` does not exist (the lookup returns HTTP 404; any other error fails).
   - At least one package must be released, unless the release is already finished: `HEAD` is
     `release-commit`, and the release `v<version>` and its tag are at that commit. Then nothing
     is created, and the release's notes are exported as `RELEASE_NOTES`.
   - The notes are a `## <name> <version>` section per released package, in workspace order,
     each followed by the body of its changelog's `## [<version>]` section, which must exist.
5. Fail if:
   - `release-commit` is not a full commit SHA, or `HEAD` is not `release-commit`;
   - a `<name>@<version>` tag for a released package already exists locally at another commit;
   - the tag `v<version>` already exists in the repository (following annotated tags) at another
     commit. GitHub ignores `--target` when that tag exists, so the release would be attached to
     the tag's commit. This happens when a release is deleted but its tag is not.
6. Create the release with
   `gh release create v<version> --title <version> --notes-file … --target <release-commit>`.
   If release `v<version>` already exists with target `release-commit`, skip this step and log it;
   if it exists with another target, fail.
7. Monorepo: tag `HEAD` with `<name>@<version>` for each released package, keeping such tags that
   already exist at `HEAD`, and push them. The push fails if the remote has one of them at another
   commit.

Re-running is safe:

- after the release was created but the tag push failed, it creates and pushes the tags without
  creating the release again;
- after the release finished (for example, to re-run a later failed step), it succeeds without
  creating anything.

A changelog section's body is the lines after its `## [<version>]` heading, up to the next `## `
heading or the first link reference definition, with blank lines trimmed at both ends.

### Changesets

Changesets writes `## 1.1.0` headings, without brackets. They are not accepted: the action looks
for `## [1.1.0]` and fails with "has no section for 1.1.0". A monorepo released with this action
needs changelogs with `## [<version>]` headings (as
[auto-changelog](https://github.com/MetaMask/auto-changelog) writes them) and a
`release.config.json`, whichever tool bumps the versions.

## Security

- No package manager (Yarn, pnpm, npm) or Node.js command runs, so no repository-controlled code
  (Yarn plugins, `.pnpmfile.cjs`, scripts) runs while the token has `contents: write`. The
  manifests and `pnpm-workspace.yaml` are only read, with jq and yq. None may run earlier in the job either (see
  [Usage](#usage)).
- `BASH_ENV` and `ENV` are cleared in the action's steps, so values an earlier step wrote to
  `$GITHUB_ENV` do not run code there. This does not protect against `$GITHUB_PATH` or other
  changes an earlier step can make.
- Manifest and changelog values reach commands as quoted shell variables, never through `${{ }}`.
- The only tags created are `<name>@<version>` for released packages, with SemVer versions.
- Repository text cannot start a workflow command in the log. The release notes (and, with debug
  logging, the step's trace) are printed between stop-commands markers with a random token.
  Names and versions are validated, and other repository values are percent-encoded, before they
  are printed. Workspace paths with control characters fail.
- `RELEASE_NOTES` is exported with a random delimiter, so changelog text cannot end the value
  early or set other variables.
