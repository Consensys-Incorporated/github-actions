# AGENTS.md

## Documentation

When you add or change an action, update the documentation in the same pull request:

- The action's own `README.md`: any section that the change makes wrong or incomplete, such as
  usage, inputs, outputs, behavior or security.
- The root `README.md`: the action's entry under **Actions**, and **Releasing npm packages** if
  the change affects `npm-is-release`, `npm-publish-release` or `npm-publish`.
- A script's usage text, if the change affects its options or checks. For niche details, the
  usage text is the source of truth, and the README points to it.
