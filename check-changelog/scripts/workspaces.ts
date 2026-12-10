// SPDX-License-Identifier: Apache-2.0
//
// Finds a repository's workspace packages: which package manager it uses, its
// workspace patterns, and which directories those patterns select.

import path from 'node:path';
import picomatch from 'picomatch';
import { parse as parseYaml } from 'yaml';

/**
 * The package managers whose workspaces the check reads.
 */
export type PackageManager = 'yarn' | 'pnpm';

/**
 * Detects the package manager from the root package.json's `packageManager`
 * field, as node-checkout-and-setup's detect-package-manager.sh does: `pnpm@…`
 * is pnpm, and `yarn@…`, no field or a value that is not a string is Yarn.
 *
 * @param packageJson - The parsed root package.json.
 * @returns The package manager. Throws for any other package manager.
 */
export function detectPackageManager(packageJson: Record<string, unknown>): PackageManager {
  const field = packageJson.packageManager;
  const name = typeof field === 'string' ? (field.split('@')[0] ?? '') : '';
  switch (name) {
    case '':
    case 'yarn':
      return 'yarn';
    case 'pnpm':
      return 'pnpm';
    default:
      throw new Error(
        `Unsupported packageManager '${name}' in package.json. Supported: yarn, pnpm.`,
      );
  }
}

/**
 * Checks that workspace patterns are an array of strings.
 *
 * @param value - The patterns as read.
 * @param source - Where they were read from, for the error message.
 * @returns The patterns.
 */
function toPatterns(value: unknown, source: string): string[] {
  if (!Array.isArray(value) || !value.every((pattern) => typeof pattern === 'string')) {
    throw new Error(`${source} must be a list of strings.`);
  }
  return value as string[];
}

/**
 * Reads the workspace patterns from the `workspaces` field of a root
 * package.json (array form only, as before pnpm support).
 *
 * @param packageJson - The parsed root package.json.
 * @returns The patterns, or an empty array if there is no `workspaces` array.
 */
export function getPackageJsonWorkspacePatterns(packageJson: Record<string, unknown>): string[] {
  if (!Array.isArray(packageJson.workspaces)) {
    return [];
  }
  return toPatterns(packageJson.workspaces, 'The workspaces field in package.json');
}

/**
 * Reads the workspace patterns from the contents of pnpm-workspace.yaml. A
 * file with no `packages` key (only settings or a catalog) has none.
 *
 * @param content - The contents of pnpm-workspace.yaml.
 * @returns The patterns, or an empty array.
 */
export function getPnpmWorkspacePatterns(content: string): string[] {
  const manifest: unknown = parseYaml(content);
  if (manifest === null || manifest === undefined) {
    return [];
  }
  if (typeof manifest !== 'object' || Array.isArray(manifest)) {
    throw new Error('pnpm-workspace.yaml must be a mapping.');
  }
  const { packages } = manifest as Record<string, unknown>;
  if (packages === undefined || packages === null) {
    return [];
  }
  return toPatterns(packages, 'The packages key in pnpm-workspace.yaml');
}

/**
 * Turns a directory pattern into a pattern for the package.json in those
 * directories, as pnpm does, so that a trailing `**` also matches zero
 * segments (`apps/*` + `/**` matches `apps/web`). A leading `./` and trailing
 * slashes are dropped; a pattern that is then empty or `.` names the root.
 *
 * @param pattern - The pattern, without a leading `!`.
 * @returns The package.json pattern.
 */
function toManifestPattern(pattern: string): string {
  const dir = pattern.replace(/^(?:\.\/)+/u, '').replace(/\/+$/u, '');
  return dir === '' || dir === '.' ? 'package.json' : `${dir}/package.json`;
}

/**
 * Builds a matcher for workspace package directories. A directory matches if
 * any pattern without a leading `!` matches it and no pattern with one does,
 * wherever the `!` pattern is in the list. Like pnpm, a pattern is matched
 * against `<directory>/package.json` with `/package.json` appended to the
 * pattern: `*` matches one path segment, `**` any number (including none), and
 * a pattern without wildcards matches only that directory.
 *
 * @param patterns - The workspace patterns.
 * @returns A function that tells whether a directory, relative to the
 * repository root and without a trailing slash (`.` for the root), is a
 * workspace package.
 */
export function createWorkspaceMatcher(patterns: string[]): (dir: string) => boolean {
  const include: string[] = [];
  const exclude: string[] = [];
  for (const pattern of patterns) {
    if (pattern.startsWith('!')) {
      exclude.push(toManifestPattern(pattern.slice(1)));
    } else {
      include.push(toManifestPattern(pattern));
    }
  }
  const isIncluded = include.length > 0 ? picomatch(include) : () => false;
  const isExcluded = exclude.length > 0 ? picomatch(exclude) : () => false;
  return (dir) => {
    const manifest = dir === '.' ? 'package.json' : `${dir}/package.json`;
    return isIncluded(manifest) && !isExcluded(manifest);
  };
}

/**
 * Finds the workspace packages among the directories that contain a
 * package.json. The repository root and directories under a `node_modules`
 * directory are never workspace packages.
 *
 * @param patterns - The workspace patterns.
 * @param packageJsonPaths - Paths of package.json files, relative to the
 * repository root.
 * @returns The package directories, sorted.
 */
export function findWorkspacePackages(patterns: string[], packageJsonPaths: string[]): string[] {
  const isWorkspace = createWorkspaceMatcher(patterns);
  const dirs = new Set<string>();
  for (const file of packageJsonPaths) {
    if (path.posix.basename(file) !== 'package.json') {
      continue;
    }
    const dir = path.posix.dirname(file);
    if (dir === '.' || dir.split('/').includes('node_modules')) {
      continue;
    }
    if (isWorkspace(dir)) {
      dirs.add(dir);
    }
  }
  return [...dirs].sort();
}

/**
 * Maps a file to the workspace package containing it. With nested packages,
 * that is the deepest one.
 *
 * @param filePath - Path relative to the repository root.
 * @param packageDirs - The workspace package directories.
 * @returns The package directory, or null if the file is in none.
 */
export function getPackageDir(filePath: string, packageDirs: string[]): string | null {
  let match: string | null = null;
  for (const dir of packageDirs) {
    if (filePath.startsWith(`${dir}/`) && (match === null || dir.length > match.length)) {
      match = dir;
    }
  }
  return match;
}
