# npm-publish-release

For a release commit, creates the GitHub release `v<root version>` with notes from the changelog.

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
- It needs only bash 4.2 or later, git, jq, `gh` and openssl, which GitHub-hosted runners provide;
  no Node.js or install. On a self-hosted macOS runner, `/bin/bash` is 3.2: put a newer bash first
  on `PATH`, or the action fails at its first step.
- Nothing from the repository may run earlier in the job: no install, build or repository script.
  While the job holds a `contents: write` token, such code could change what later steps run
  (through `$GITHUB_ENV` or `$GITHUB_PATH`) or the files this action reads. Build and publish in
  other jobs.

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

- every file it reads (`package.json` files, changelogs, `release.config.json`) is a regular file
  committed at `HEAD`, with no staged or unstaged changes;
- in a monorepo, every `package.json` committed at `HEAD` is present in the working tree;
- no file in the index is marked skip-worktree (as a sparse checkout does) or assume-unchanged,
  since `git diff` would then not show how the working tree differs from `HEAD`.

Steps:

1. Read the root `package.json`: `version` (must be valid SemVer) and `repository.url` (must be
   `https:` or `git+https:`).
2. **Single package** (no `workspaces`): the notes are the body of the `## [<version>]` section
   of `CHANGELOG.md`, which must exist and be non-empty.
3. **Monorepo** (`workspaces` present): `release.config.json` must contain
   `{"versioningStrategy": "independent"}`; fixed versioning is not supported.
   - Workspaces are listed without running Yarn, root first, as `yarn workspaces list` does.
     Patterns may be `<dir>/*` or literal paths; anything else (`**`, braces, `..`) fails.
     Nested workspaces are followed.
   - A workspace is released if it is not private, its version is not `0.0.0`, and the tag
     `<name>@<version>` does not exist (the lookup returns HTTP 404; any other error fails).
   - At least one package must be released, unless the release is already finished: `HEAD` is
     `release-commit`, and the release `v<version>` and its tag are at that commit. Then nothing
     is created, and the release's notes are exported as `RELEASE_NOTES`.
   - The notes are a `## <name> <version>` section per released package, in workspace order,
     each followed by the body of its changelog's `## [<version>]` section, which must exist.
4. Fail if:
   - `release-commit` is not a full commit SHA, or `HEAD` is not `release-commit`;
   - a `<name>@<version>` tag for a released package already exists locally at another commit;
   - the tag `v<version>` already exists in the repository (following annotated tags) at another
     commit. GitHub ignores `--target` when that tag exists, so the release would be attached to
     the tag's commit. This happens when a release is deleted but its tag is not.
5. Create the release with
   `gh release create v<version> --title <version> --notes-file … --target <release-commit>`.
   If release `v<version>` already exists with target `release-commit`, skip this step and log it;
   if it exists with another target, fail.
6. Monorepo: tag `HEAD` with `<name>@<version>` for each released package, keeping such tags that
   already exist at `HEAD`, and push them. The push fails if the remote has one of them at another
   commit.

Re-running is safe:

- after the release was created but the tag push failed, it creates and pushes the tags without
  creating the release again;
- after the release finished (for example, to re-run a later failed step), it succeeds without
  creating anything.

A changelog section's body is the lines after its `## [<version>]` heading, up to the next `## `
heading or the first link reference definition, with blank lines trimmed at both ends.

## Security

- No Yarn, npm or Node.js command runs, so no repository-controlled code (Yarn plugins, scripts)
  runs while the token has `contents: write`. None may run earlier in the job either (see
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
