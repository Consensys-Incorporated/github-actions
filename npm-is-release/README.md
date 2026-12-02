# npm-is-release

On a push, decides whether the pushed commit is a release: the root `package.json` `version`
changed since the commit before the push, and, optionally, the commit message starts with one of
a set of prefixes.

Ported from [`MetaMask/action-is-release`](https://github.com/MetaMask/action-is-release) v2
(MIT; see [NOTICE](NOTICE)).

## Usage

```yaml
on:
  push:
    branches: [main]

jobs:
  is-release:
    runs-on: ubuntu-latest
    permissions:
      contents: read
    outputs:
      IS_RELEASE: ${{ steps.is-release.outputs.IS_RELEASE }}
    steps:
      - id: is-release
        uses: Consensys-Incorporated/github-actions/npm-is-release@<sha> # <tag>
        with:
          commit-starts-with: 'Release [version],Release v[version]'

  publish:
    needs: is-release
    if: ${{ needs.is-release.outputs.IS_RELEASE == 'true' }}
    runs-on: ubuntu-latest
    steps:
      - run: echo publishing
```

## Inputs

| Input                | Default                      | Description                                                                                                             |
| -------------------- | ---------------------------- | ----------------------------------------------------------------------------------------------------------------------- |
| `commit-starts-with` | `''`                         | Prefixes separated by commas or newlines; `[version]` is replaced by the new version. If empty, a version change alone makes a release. |
| `commit-message`     | `''`                         | Message to check instead of the subject of the checked-out commit.                                                      |
| `before`             | `${{ github.event.before }}` | The full SHA (40 or 64 hexadecimal characters) of the commit to compare with.                                           |
| `github-token`       | `${{ github.token }}`        | Used only to fetch `before` when it is missing (private repositories, multi-commit pushes). Not stored in `.git/config`. |
| `skip-checkout`      | `false`                      | Reuse the caller's checkout. `before` must be reachable or fetchable from it. Uncommitted changes are ignored.          |

## Outputs

| Output       | Description         |
| ------------ | ------------------- |
| `IS_RELEASE` | `true` or `false`. |

## Behavior

1. Unless `skip-checkout`, check out `github.sha` with `fetch-depth: 2`.
2. Check that `before` is a full commit SHA, and fail if it is not.
3. If `before` is not in the repository (a push may contain more than one commit), fetch it,
   passing `github-token` to that command only, and fail if the fetch fails. In a shallow clone,
   such as the action's checkout, fetch only that commit (`--depth=1`); a full clone is not made
   shallow. For a single-commit push, `before` is already in the checkout, so nothing is fetched.
4. Read the root `package.json` version at `before` and at `HEAD` (the committed file, not the
   working tree), and fail if either is missing or not valid semver. If they are equal, not a release.
5. If `commit-starts-with` is set and the message matches none of the prefixes, not a release.
6. Otherwise, a release.

A push that creates a branch has an all-zero `before`, with no commit to compare with, so the
action fails. Use it on pushes to an existing branch.
