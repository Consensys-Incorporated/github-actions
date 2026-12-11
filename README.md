# Consensys GitHub Actions

https://github.com/Consensys-Incorporated/github-actions is the single source of truth for the
GitHub Actions and reusable workflows we use.

## Actions

Each action's README documents it; an action without one is linked to its `action.yml`.

- [`check-changelog`](check-changelog): on a pull request, fails if a public workspace package
  has user-facing changes but its `CHANGELOG.md` has no entry linking the pull request. Reads Yarn
  workspaces and pnpm workspaces, with patterns limited to `<dir>` and `<dir>/*`, and requires the
  root `package.json`'s `packageManager` field.
- [`check-skip-merge-queue`](check-skip-merge-queue): in a merge queue run, reports whether the
  pull request's own run already tested the merge group's tree, so expensive jobs can be skipped.
- [`docs-build`](docs-build/action.yml): builds a docs site with npm.
- [`docs-case-check`](docs-case-check/action.yml): checks the case of documentation file names.
- [`docs-link-check`](docs-link-check/action.yml): checks documentation links.
- [`docs-lint-all`](docs-lint-all/action.yml): runs a docs repository's `lint` and `typecheck`
  npm scripts.
- [`docs-spelling-check`](docs-spelling-check): lints documentation spelling and style with
  [Vale](https://vale.sh/docs/), as an action or from a local copy of this repository.
- [`java-capture-test-timings`](java-capture-test-timings/action.yml): caches per-class test
  times from a stage's JUnit XML, for timing-based test sharding.
- [`java-docker-metadata`](java-docker-metadata/action.yml): computes a Java project image's Docker
  tags, whether to push it, its build date and its git ref.
- [`java-get-project-version`](java-get-project-version/action.yml): reads a Gradle project's
  version (`./gradlew printVersion`).
- [`java-merge-junit-xml`](java-merge-junit-xml/action.yml): merges Gradle's JUnit XML files into
  one `<testsuites>` file.
- [`java-report-slowest-tests`](java-report-slowest-tests/action.yml): reports the slowest JUnit
  test classes in the job summary.
- [`java-setup-gradle`](java-setup-gradle/action.yml): sets up a JDK and Gradle, optionally with
  one Gradle cache entry shared by every job.
- [`node-checkout-and-setup`](node-checkout-and-setup): checks out a Yarn 4 or pnpm project if
  needed, sets up Node.js and Corepack, and installs dependencies, optionally caching
  `node_modules`. Use it instead of setting up a package manager by hand. A job that installs
  requires the root `package.json`'s `packageManager` field, and with Yarn a `workspaces` field,
  if any, that is an array.
- [`npm-is-release`](npm-is-release): on a push, decides whether the pushed commit is a release.
- [`npm-publish`](npm-publish): publishes, staged and with OIDC (trusted publishing), the public
  workspace packages whose version is not on npm yet. Supports Yarn 4.16 or later and pnpm 11.28.13
  or later 11.x, or 12.7.0 or later, and requires the root `package.json`'s `packageManager`
  field; pnpm projects need npm 11.15.0 or later (Node.js 24.18.0 or later 24.x, or 26.3.0 or
  later), and pnpm workspaces mikefarah yq v4, which GitHub-hosted runners provide.
- [`npm-publish-release`](npm-publish-release): creates the GitHub release for a release commit,
  with notes from the changelog, and tags each released package in a monorepo. Supports Yarn and
  pnpm workspaces, with exact-path and `<dir>/*` patterns, and requires the root `package.json`'s
  `packageManager` field. Needs bash 5 and jq 1.7 or later (not ubuntu-22.04), and for pnpm
  workspaces mikefarah yq v4, which GitHub-hosted runners provide.
- [`renovatebot`](renovatebot): runs Renovate with a GitHub App.
- [`slack-notify`](slack-notify/action.yml): posts a notification to a Slack channel.

## Reusable workflows

- [`trivy`](.github/workflows/trivy.yml): scans the repository, or a published image, with Trivy
  and uploads the results to the Security tab. Usage is in the file header. It replaces the
  removed `trivy` and `trivy-update-cache` actions; callers delete their `trivy-cache.yml`.
- [`workflow-audit`](.github/workflows/workflow-audit.yml): fails when a `uses:` points at a
  commit that exists only in a fork (an impostor commit), at a tag or branch instead of a full SHA,
  or at a SHA whose version comment is wrong. Meant to be a required check. Usage is in the file
  header.

## Releasing npm packages

Three actions release packages from a push, each in its own job, in this order:

1. [`npm-is-release`](npm-is-release) decides whether the pushed commit is a release: the root
   `package.json` version changed, and optionally the commit message has a given prefix. Expose
   its `IS_RELEASE` output as a job output, and run the jobs below only if it is `'true'`.
2. [`npm-publish-release`](npm-publish-release) creates the GitHub release `v<version>` and, in a
   monorepo, pushes a `<name>@<version>` tag per released package. Its job has
   `contents: write`, and nothing from the repository may run in it. It needs bash 5 and jq 1.7
   or later, so not ubuntu-22.04. The root `package.json`
   must name the package manager in its `packageManager` field, such as `"yarn@4.19.0"` or
   `"pnpm@12.26.0"`. It finds a monorepo's packages in the `workspaces` array of `package.json`
   (Yarn) or in `pnpm-workspace.yaml` (pnpm); patterns may only be exact paths and `<dir>/*`,
   each optionally with a leading `!`. A monorepo needs a `release.config.json` with
   `{"versioningStrategy": "independent"}`, and every changelog needs `## [<version>]` headings;
   Changesets' `## <version>` headings are not accepted.
3. [`npm-publish`](npm-publish) publishes to npm, with OIDC, every public package whose version
   is not there yet, from the same package list as `npm-publish-release`, and also requires
   `packageManager`. Run it with
   `dry-run: true` in one job, then with `dry-run: false` in a job with `id-token: write`,
   typically in an environment such as `npm-publish`. Neither job installs or builds: build in
   another job and restore the output as an artifact. For pnpm, both jobs need npm 11.15.0 or
   later, which Node.js 24.18.0 or later 24.x, or 26.3.0 or later, bundles.

Only `IS_RELEASE` passes between these jobs. The other two read the versions from the checked-out
release commit, and `npm-publish` also restores the build output from a build job.

`npm-publish` cannot publish a package's first version. Before the first release of a new
package, publish and deprecate a placeholder and configure its trusted publisher, as described in
[New packages](npm-publish/README.md#new-packages).
