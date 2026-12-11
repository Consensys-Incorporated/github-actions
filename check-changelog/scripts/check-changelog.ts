// SPDX-License-Identifier: Apache-2.0
//
// Fails if a public workspace package has user-facing changes but its
// CHANGELOG.md has no entry linking the pull request. Ported from
// MetaMask/github-tools src/changelog-check.mts.
//
// The workspace packages are the directories with a package.json that match
// the workspace patterns: the `packages` list in pnpm-workspace.yaml if the
// root package.json's `packageManager` (required) is pnpm, its `workspaces`
// array if it is Yarn. With no patterns, the repository is a single package.
// See README.md for the pattern rules.
//
// Usage: node check-changelog.js <repo-path> <base-branch> <pr-number>

import { parseChangelog } from '@metamask/auto-changelog';
import { execFileSync } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import fs from 'node:fs/promises';
import path from 'node:path';
import semver from 'semver';

import { analyzePackageJsonDiff } from './package-json-diff.ts';
import type { PackageJsonChanges } from './package-json-diff.ts';
import {
  detectPackageManager,
  findWorkspacePackages,
  getPackageDir,
  getPackageJsonWorkspacePatterns,
  getPnpmWorkspacePatterns,
} from './workspaces.ts';

type PackageJson = {
  private?: boolean;
};

type ChangedPackage = { packageDir: string; newVersion?: string | undefined };

/**
 * Lockfiles, ignored inside a package. A package has one when the workspace
 * does not share a lockfile (pnpm's shared-workspace-lockfile=false, for
 * example), and a change to it is not a change to the package's code.
 */
const LOCKFILE_NAMES = new Set(['package-lock.json', 'pnpm-lock.yaml', 'yarn.lock']);

/**
 * The token that resumes workflow commands, while they are stopped.
 */
let stopToken: string | undefined;

/**
 * Stops the runner from processing workflow commands in the output, which
 * includes text from the pull request (changelog lines, versions, paths). A
 * `\r` in that text starts a new line for the runner, which could then be a
 * `::command::`.
 */
function stopCommands(): void {
  stopToken = randomUUID();
  console.log(`::stop-commands::${stopToken}`);
}

/**
 * Resumes workflow commands stopped by stopCommands.
 */
function resumeCommands(): void {
  if (stopToken !== undefined) {
    console.log(`::${stopToken}::`);
    stopToken = undefined;
  }
}

/**
 * Emits a warning annotation. Commands are resumed around it, and the message
 * is escaped so it stays on one line.
 *
 * @param message - The message.
 */
function logWarning(message: string): void {
  const stopped = stopToken !== undefined;
  resumeCommands();
  const escaped = message.replace(/%/gu, '%25').replace(/\r/gu, '%0D').replace(/\n/gu, '%0A');
  console.log(`::warning::${escaped}`);
  if (stopped) {
    stopCommands();
  }
}

/**
 * Logs an error message in red. It goes to stdout, like the rest of the
 * output, so the runner sees it in order with the stop-commands markers.
 *
 * @param message - The message.
 */
function logError(message: string): void {
  console.log(`\x1b[31m${message}\x1b[0m`);
}

/**
 * Formats an unknown error.
 *
 * @param error - The error.
 * @returns Its message.
 */
function errorMessage(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}

/**
 * Runs git in the repository and returns stdout.
 *
 * @param repoPath - The repository.
 * @param args - git arguments.
 * @returns stdout, without the trailing newline.
 */
function git(repoPath: string, args: string[]): string {
  return execFileSync('git', args, {
    cwd: repoPath,
    encoding: 'utf8',
    maxBuffer: 256 * 1024 * 1024,
    stdio: ['ignore', 'pipe', 'pipe'],
  }).replace(/\n$/u, '');
}

/**
 * Reads a file from the checkout, refusing one that is, or is under, a
 * symbolic link: the pull request controls the checkout, and a link could
 * point at any file on the runner, whose contents could then end up in an
 * error message.
 *
 * @param repoPath - The repository.
 * @param filePath - Path relative to the repository.
 * @returns The contents. Throws ENOENT as fs.readFile does.
 */
async function readRepoFile(repoPath: string, filePath: string): Promise<string> {
  const fullPath = path.join(repoPath, filePath);
  const realPath = await fs.realpath(fullPath);
  if (realPath !== path.join(await fs.realpath(repoPath), filePath)) {
    throw new Error(`${filePath} is a symbolic link or is under one; refusing to read it`);
  }
  return fs.readFile(realPath, 'utf-8');
}

/**
 * Gets the workspace patterns. The package manager, from the root
 * package.json's `packageManager` field, decides where they are read from:
 * pnpm-workspace.yaml's `packages` for pnpm, the root package.json's
 * `workspaces` array for Yarn.
 *
 * @param repoPath - The repository.
 * @returns The patterns, or an empty array for a single package.
 */
async function getWorkspacePatterns(repoPath: string): Promise<string[]> {
  const content = await readRepoFile(repoPath, 'package.json');
  const packageJson = JSON.parse(content) as Record<string, unknown>;
  const packageManager = detectPackageManager(packageJson);
  switch (packageManager) {
    case 'yarn':
      return getPackageJsonWorkspacePatterns(packageJson);
    case 'pnpm': {
      // pnpm ignores the field, so it can't say which packages are workspaces.
      if (packageJson.workspaces !== undefined) {
        throw new Error(
          'package.json has a workspaces field, but its packageManager is pnpm, which reads workspaces only from pnpm-workspace.yaml. Move the patterns to the packages key of pnpm-workspace.yaml and remove the field.',
        );
      }
      let workspaceContent: string;
      try {
        workspaceContent = await readRepoFile(repoPath, 'pnpm-workspace.yaml');
      } catch (error) {
        if (error instanceof Error && 'code' in error && error.code === 'ENOENT') {
          return [];
        }
        throw error;
      }
      return getPnpmWorkspacePatterns(workspaceContent);
    }
    default:
      throw new Error(`Unsupported package manager: ${String(packageManager satisfies never)}`);
  }
}

/**
 * Lists the package.json files at HEAD, and those the pull request changes,
 * which include the ones it deletes.
 *
 * @param repoPath - The repository.
 * @param changedFiles - The changed files.
 * @returns Paths relative to the repository.
 */
function getPackageJsonPaths(repoPath: string, changedFiles: string[]): string[] {
  const isPackageJson = (file: string): boolean => path.posix.basename(file) === 'package.json';
  const atHead = git(repoPath, ['ls-tree', '-r', '-z', '--name-only', 'HEAD'])
    .split('\0')
    .filter((file) => file !== '' && isPackageJson(file));
  return [...new Set([...atHead, ...changedFiles.filter(isPackageJson)])];
}

/**
 * Fetches the base branch and lists the files changed since the merge base.
 *
 * @param repoPath - The repository.
 * @param baseRef - The base branch.
 * @returns Changed file paths.
 */
function getChangedFiles(repoPath: string, baseRef: string): string[] {
  try {
    git(repoPath, ['fetch', 'origin', baseRef]);
  } catch (error) {
    // The checkout does not persist credentials, so this fetch fails for a
    // private repository. The checkout fetched all branches, so origin/<base>
    // is usually present already.
    try {
      git(repoPath, ['rev-parse', '--verify', '--quiet', `refs/remotes/origin/${baseRef}`]);
      logWarning(
        `Could not fetch ${baseRef}; using origin/${baseRef} from the checkout. ${errorMessage(error)}`,
      );
    } catch {
      logError(`Failed to get changed files: ${errorMessage(error)}`);
      throw error;
    }
  }

  try {
    // -z: otherwise git C-quotes a path with control characters, which then
    // maps to no package, so a change could be hidden that way.
    // --no-renames: otherwise a moved file is listed only at its new path, so
    // moving code out of a package would not count as a change to it.
    return git(repoPath, [
      '-c',
      'core.quotePath=false',
      'diff',
      '-z',
      '--no-renames',
      '--name-only',
      `origin/${baseRef}...HEAD`,
    ])
      .split('\0')
      .filter(Boolean);
  } catch (error) {
    logError(`Failed to get changed files: ${errorMessage(error)}`);
    throw error;
  }
}

/**
 * Classifies the changes to a package.json since the merge base.
 *
 * @param repoPath - The repository.
 * @param filePath - The package.json path.
 * @param baseRef - The base branch.
 * @returns The classification; no changes if the diff fails.
 */
function analyzePackageJsonChanges(
  repoPath: string,
  filePath: string,
  baseRef: string,
): PackageJsonChanges {
  try {
    const diff = git(repoPath, ['diff', '-U9999', `origin/${baseRef}...HEAD`, '--', filePath]);
    return analyzePackageJsonDiff(diff);
  } catch (error) {
    logError(`Failed to analyze package.json changes in ${filePath}: ${errorMessage(error)}`);
    return analyzePackageJsonDiff('');
  }
}

/**
 * Whether a file existed at the merge base and is deleted at HEAD.
 *
 * @param repoPath - The repository.
 * @param filePath - Path relative to the repository.
 * @param baseRef - The base branch.
 * @returns True if the diff since the merge base deletes the file.
 */
function isDeletedSinceBase(repoPath: string, filePath: string, baseRef: string): boolean {
  // --no-renames: a moved package must count as deleted from its old path.
  const output = git(repoPath, [
    'diff',
    '--no-renames',
    '--name-only',
    '--diff-filter=D',
    `origin/${baseRef}...HEAD`,
    '--',
    filePath,
  ]);
  return output !== '';
}

/**
 * Whether a file exists in the checkout (the pull request head). Does not
 * follow a symbolic link, and reads nothing.
 *
 * @param repoPath - The repository.
 * @param filePath - Path relative to the repository.
 * @returns True if the path exists.
 */
async function existsAtHead(repoPath: string, filePath: string): Promise<boolean> {
  try {
    await fs.lstat(path.join(repoPath, filePath));
    return true;
  } catch {
    return false;
  }
}

/**
 * Reads a package's visibility from its package.json.
 *
 * @param repoPath - The repository.
 * @param packageJsonPath - Path relative to the repository.
 * @returns 'missing' if the file does not exist, 'private' if it has
 * `"private": true`, otherwise 'public' (also if it can't be read or parsed).
 */
async function getPackageVisibility(
  repoPath: string,
  packageJsonPath: string,
): Promise<'missing' | 'private' | 'public'> {
  try {
    const content = await readRepoFile(repoPath, packageJsonPath);
    return (JSON.parse(content) as PackageJson).private === true ? 'private' : 'public';
  } catch (error) {
    if (error instanceof Error && 'code' in error && error.code === 'ENOENT') {
      return 'missing';
    }
    logError(`Failed to check if package is private: ${errorMessage(error)}`);
    return 'public';
  }
}

/**
 * Throws unless the changelog section to check has an entry linking the PR.
 * The section is `packageVersion` if given (which must exist and be
 * non-empty), otherwise Unreleased.
 *
 * @param args - Arguments.
 * @param args.repoPath - The repository.
 * @param args.changelogPath - Path to CHANGELOG.md, relative to the repository.
 * @param args.prNumber - The pull request number.
 * @param args.packageVersion - The package's new version, for a version bump.
 */
async function checkChangelogFile({
  repoPath,
  changelogPath,
  prNumber,
  packageVersion,
}: {
  repoPath: string;
  changelogPath: string;
  prNumber: string;
  packageVersion?: string | null;
}): Promise<void> {
  try {
    const changelogContent = await readRepoFile(repoPath, changelogPath);
    if (!changelogContent) {
      throw new Error('CHANGELOG.md is empty or missing');
    }

    const changelog = parseChangelog({
      changelogContent,
      repoUrl: '',
      shouldExtractPrLinks: true,
    });

    let releaseSection = 'Unreleased';
    if (packageVersion) {
      // auto-changelog rejects non-semver release headers, so no section
      // could match.
      if (!semver.valid(packageVersion)) {
        throw new Error(
          `The new version '${packageVersion}' in ${path.join(path.dirname(changelogPath), 'package.json')} is not valid semver, so its changelog section can't be checked. If the changelog is up to date, you can bypass this check by adding the 'no-changelog' label to the PR.`,
        );
      }
      const versionChanges = changelog.getReleaseChanges(packageVersion);
      if (versionChanges && Object.keys(versionChanges).length > 0) {
        releaseSection = packageVersion;
      } else {
        throw new Error(
          `Could not find section for version '${packageVersion}' in the changelog ("${changelogPath}").`,
        );
      }
    }

    const changes = changelog.getReleaseChanges(releaseSection);
    const linked = Object.values(changes)
      .flat()
      .some((entry) => entry.prNumbers.includes(prNumber));
    if (!linked) {
      throw new Error(
        `There are changes made to this package that may not be reflected in the changelog ("${changelogPath}"). If the changes you've introduced are user-facing, please document them under the "${releaseSection}" section, making sure to link the entries to the current PR. If the changelog is up to date, you can bypass this check by adding the 'no-changelog' label to the PR.`,
      );
    }
  } catch (error) {
    if (error instanceof Error && 'code' in error && error.code === 'ENOENT') {
      throw new Error(`CHANGELOG.md not found at ${changelogPath}`);
    }
    throw error;
  }
}

/**
 * Finds the public packages with changes that need a changelog entry.
 *
 * @param files - Changed files.
 * @param packageDirs - The workspace package directories.
 * @param repoPath - The repository.
 * @param baseRef - The base branch.
 * @returns The changed packages.
 */
async function getChangedPackages(
  files: string[],
  packageDirs: string[],
  repoPath: string,
  baseRef: string,
): Promise<ChangedPackage[]> {
  const changedPackages = new Map<string, ChangedPackage>();
  const visibilityCache = new Map<string, 'missing' | 'private' | 'public'>();

  for (const file of files) {
    if (file.startsWith('.github/workflows/')) {
      continue;
    }

    let packageDir = getPackageDir(file, packageDirs);
    let visibility: 'missing' | 'private' | 'public' | undefined;
    while (packageDir !== null) {
      visibility = visibilityCache.get(packageDir);
      if (visibility === undefined) {
        const packageJsonPath = path.join(packageDir, 'package.json');
        visibility = await getPackageVisibility(repoPath, packageJsonPath);
        if (visibility === 'missing') {
          // Every package directory has a package.json at HEAD or in the
          // diff, so a missing one was deleted, unless it is a link to
          // nothing.
          if (!isDeletedSinceBase(repoPath, packageJsonPath, baseRef)) {
            throw new Error(
              `${file} is in ${packageDir}, whose package.json can't be read and is not deleted by the pull request.`,
            );
          }
          console.log(`Skipping ${packageDir}: its package.json was deleted`);
        }
        visibilityCache.set(packageDir, visibility);
      }
      // A file that is still there after its package's package.json was
      // deleted (a nested package folded into the one around it) belongs to
      // the enclosing package, if any.
      if (visibility !== 'missing' || !(await existsAtHead(repoPath, file))) {
        break;
      }
      const deletedDir = packageDir;
      packageDir = getPackageDir(
        file,
        packageDirs.filter((dir) => dir.length < deletedDir.length),
      );
    }
    if (packageDir === null || visibility !== 'public') {
      continue;
    }

    if (
      file.match(/\.(test|spec)\./u) ||
      file.includes('__tests__/') ||
      file.includes('/docs/') ||
      file.endsWith('CHANGELOG.md') ||
      LOCKFILE_NAMES.has(path.posix.basename(file))
    ) {
      continue;
    }

    let newVersion: string | undefined;
    // Only the package's manifest, not other files ending in package.json
    // (schema-package.json) or nested package.json files (test fixtures).
    if (file === path.join(packageDir, 'package.json')) {
      const changes = analyzePackageJsonChanges(repoPath, file, baseRef);
      if (!changes.hasChanges) {
        continue;
      }
      if (changes.isVersionOnly) {
        console.log(`Skipping package.json in ${packageDir} as it only contains version changes`);
        continue;
      }
      if (changes.isVersionDowngrade) {
        console.log(
          `Skipping package.json in ${packageDir} as it contains a version downgrade (revert)`,
        );
        continue;
      }
      if (changes.isDevDependencyOnly) {
        console.log(
          `Skipping package.json in ${packageDir} as it only contains dev dependency changes`,
        );
        continue;
      }
      if (changes.isVersionAndDevDependencyOnly) {
        console.log(
          `Skipping package.json in ${packageDir} as it only contains version and dev dependency changes`,
        );
        continue;
      }
      newVersion = changes.newVersion;
    }

    const existing = changedPackages.get(packageDir);
    changedPackages.set(packageDir, {
      packageDir,
      newVersion: existing?.newVersion ?? newVersion,
    });
  }

  return Array.from(changedPackages.values());
}

/**
 * Runs the check.
 *
 * @param argv - Command-line arguments after the script path.
 */
async function main(argv: string[]): Promise<void> {
  const [repoPath, baseRef, prNumber] = argv;
  if (!repoPath || !baseRef || !prNumber) {
    throw new Error('Usage: node check-changelog.js <repo-path> <base-branch> <pr-number>');
  }

  const fullRepoPath = path.resolve(process.cwd(), repoPath);
  try {
    await fs.access(fullRepoPath);
  } catch {
    throw new Error(`Repository path not found: ${fullRepoPath}`);
  }

  const workspacePatterns = await getWorkspacePatterns(fullRepoPath);

  const checkSinglePackage = async (): Promise<void> => {
    console.log('Running in single-repo mode - checking changelog for the entire repository...');
    await checkChangelogFile({ repoPath: fullRepoPath, changelogPath: 'CHANGELOG.md', prNumber });
    console.log('CHANGELOG.md has been correctly updated.');
  };

  if (workspacePatterns.length === 0) {
    await checkSinglePackage();
    return;
  }

  const changedFiles = getChangedFiles(fullRepoPath, baseRef);
  const packageDirs = findWorkspacePackages(
    workspacePatterns,
    getPackageJsonPaths(fullRepoPath, changedFiles),
  );
  // The root is never a workspace package here, so patterns that match only
  // the root (`packages: ['.']`) or nothing leave a single package.
  if (packageDirs.length === 0) {
    console.log('The workspace patterns match no package other than the root.');
    await checkSinglePackage();
    return;
  }

  console.log('Running in monorepo mode - checking changelogs for changed packages...');

  if (changedFiles.length === 0) {
    console.log('No changed files found. Exiting successfully.');
    return;
  }

  const changedPackages = await getChangedPackages(
    changedFiles,
    packageDirs,
    fullRepoPath,
    baseRef,
  );
  if (changedPackages.length === 0) {
    console.log('No package code changes detected that would require changelog updates.');
    return;
  }

  const results = await Promise.all(
    changedPackages.map(async ({ packageDir, newVersion }) => {
      const changelogPath = path.join(packageDir, 'CHANGELOG.md');
      try {
        await checkChangelogFile({
          repoPath: fullRepoPath,
          changelogPath,
          prNumber,
          packageVersion: newVersion ?? null,
        });
        console.log(`CHANGELOG.md for ${packageDir} has been correctly updated.`);
        return true;
      } catch (error) {
        logError(`Changelog check failed for package ${packageDir}: ${errorMessage(error)}`);
        return false;
      }
    }),
  );

  if (results.includes(false)) {
    throw new Error('One or more changelog checks failed');
  }
}

if (import.meta.main) {
  stopCommands();
  main(process.argv.slice(2))
    .catch((error: unknown) => {
      logError(errorMessage(error));
      process.exitCode = 1;
    })
    .finally(resumeCommands);
}
