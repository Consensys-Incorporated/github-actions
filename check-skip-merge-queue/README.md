# check-skip-merge-queue

In a `merge_group` run, reports whether the pull request is first in the merge queue and its
head commit already contains the merge group's base commit (`merge_group.base_sha`, the commit the
group was built on). In that case the merge group's tree is the pull request head's tree, which the
pull request's own `pull_request` run already tested, and the caller can skip its expensive jobs.

Ported from `MetaMask/github-tools/.github/actions/check-skip-merge-queue` v1.

## Usage

The action makes only API calls; it needs no checkout.

```yaml
on:
  merge_group:

jobs:
  check-skip-merge-queue:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      pull-requests: read
    outputs:
      skip: ${{ steps.check.outputs.up-to-date }}
    steps:
      - id: check
        uses: Consensys-Incorporated/github-actions/check-skip-merge-queue@<sha> # <tag>

  test:
    needs: check-skip-merge-queue
    if: ${{ needs.check-skip-merge-queue.outputs.skip != 'true' }}
    runs-on: ubuntu-latest
    steps:
      - run: echo testing
```

## Inputs

| Input          | Default                                    | Description                                                                     |
| -------------- | ------------------------------------------ | ------------------------------------------------------------------------------- |
| `head-ref`     | `${{ github.event.merge_group.head_ref }}` | Merge group head ref (`…/pr-<number>-<sha>`).                                   |
| `base-sha`     | `${{ github.event.merge_group.base_sha }}` | The commit the merge group was built on.                                        |
| `base-ref`     | `${{ github.event.merge_group.base_ref }}` | Base branch, with or without `refs/heads/`. Used only when `base-sha` is empty. |
| `github-token` | `${{ github.token }}`                      | Needs `pull-requests: read` and `contents: read`.                               |

## Outputs

| Output       | Description                                                                                                                                                                         |
| ------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `up-to-date` | `true` if the pull request is first in the queue and its head commit is `identical` to or `ahead` of the merge group's base commit. `false` otherwise, and whenever a lookup fails. |
| `pr-number`  | The pull request number, once the pull request is found.                                                                                                                            |
