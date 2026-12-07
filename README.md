# Consensys GitHub Actions

https://github.com/Consensys-Incorporated/github-actions is the single source of truth for the
GitHub Actions and reusable workflows we use.

## Actions

Each action's README documents it; an action without one is linked to its `action.yml`.

- [`check-changelog`](check-changelog): on a pull request, fails if a public workspace package
  has user-facing changes but its `CHANGELOG.md` has no entry linking the pull request.
- [`check-skip-merge-queue`](check-skip-merge-queue): in a merge queue run, reports whether the
  pull request's own run already tested the merge group's tree, so expensive jobs can be skipped.
- [`docker_image_sanitize_input`](docker_image_sanitize_input/action.yml): validates a Docker
  image reference against a strict pattern.
- [`dockerhub-scan-push`](dockerhub-scan-push/action.yml): builds a container image, scans it with
  Trivy and pushes it to Docker Hub.
- [`docs-build`](docs-build/action.yml): builds a docs site with npm.
- [`docs-case-check`](docs-case-check/action.yml): checks the case of documentation file names.
- [`docs-link-check`](docs-link-check/action.yml): checks documentation links.
- [`docs-lint-all`](docs-lint-all/action.yml): runs a docs repository's `lint` and `typecheck`
  npm scripts.
- [`docs-spelling-check`](docs-spelling-check): lints documentation spelling and style with
  [Vale](https://vale.sh/docs/), as an action or from a local copy of this repository.
- [`download-artifact-from-private-repo`](download-artifact-from-private-repo/action.yml):
  downloads a workflow artifact from a private repository, with a GitHub App token.
- [`ecr-scan-push`](ecr-scan-push/action.yml): builds a container image, scans it with Trivy and
  pushes it to Amazon ECR.
- [`java-docker-metadata`](java-docker-metadata/action.yml): computes a Java project image's Docker
  tags, whether to push it, its build date and its git ref.
- [`java-get-project-version`](java-get-project-version/action.yml): reads a Gradle project's
  version (`./gradlew printVersion`).
- [`java-report-slowest-tests`](java-report-slowest-tests/action.yml): reports the slowest JUnit
  test classes in the job summary.
- [`java-setup-gradle`](java-setup-gradle/action.yml): sets up a JDK and Gradle.
- [`node-checkout-and-setup`](node-checkout-and-setup): checks out a Yarn 4 project if needed,
  sets up Node.js and Corepack, and installs dependencies, optionally caching `node_modules`.
- [`npm-is-release`](npm-is-release): on a push, decides whether the pushed commit is a release.
- [`npm-publish`](npm-publish): publishes, staged and with OIDC (trusted publishing), the public
  workspace packages whose version is not on npm yet.
- [`npm-publish-release`](npm-publish-release): creates the GitHub release for a release commit,
  with notes from the changelog, and tags each released package in a monorepo.
- [`renovatebot`](renovatebot): runs Renovate with a GitHub App.
- [`secure_github_binary_download`](secure_github_binary_download/action.yml): downloads a GitHub
  release binary and verifies its SHA-256 checksum.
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
   `contents: write`, and nothing from the repository may run in it.
3. [`npm-publish`](npm-publish) publishes to npm, with OIDC, every public package whose version
   is not there yet. Run it with `dry-run: true` in one job, then with `dry-run: false` in a job
   with `id-token: write`, typically in an environment such as `npm-publish`. Neither job installs
   or builds: build in another job and restore the output as an artifact.

Only `IS_RELEASE` passes between these jobs. The other two read the versions from the checked-out
release commit, and `npm-publish` also restores the build output from a build job.

`npm-publish` cannot publish a package's first version. Before the first release of a new
package, publish and deprecate a placeholder and configure its trusted publisher, as described in
[New packages](npm-publish/README.md#new-packages).
