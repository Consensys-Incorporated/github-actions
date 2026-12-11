// SPDX-License-Identifier: Apache-2.0
//
// Finds a repository's workspace packages: which package manager it uses, its
// workspace patterns, and which directories those patterns select.

import path from 'node:path';
import { parse as parseYaml } from 'yaml';

/**
 * The package managers whose workspaces the check reads.
 */
export type PackageManager = 'yarn' | 'pnpm';

/**
 * A valid `packageManager` value; README.md states the rule. The version is
 * SemVer 2.0.0 (no leading zeros, in numeric prerelease identifiers either),
 * and the build part (`+<hash>`) has non-empty dot-separated identifiers. The
 * shell scripts use the same expression.
 */
const PACKAGE_MANAGER_PATTERN =
  /^(yarn|pnpm)@(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-(0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*)(\.(0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*))*)?(\+[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*)?$/u;

/**
 * Reduces repository text to `[A-Za-z0-9._-]` before it goes into a message,
 * so that it can't carry a workflow command.
 *
 * @param value - The text.
 * @returns The text without any other character.
 */
function toSafeText(value: string): string {
  return value.replace(/[^A-Za-z0-9._-]/gu, '');
}

/**
 * Detects the package manager from the root package.json's `packageManager`
 * field, which is required: `pnpm@<version>` is pnpm and `yarn@<version>` is
 * Yarn.
 *
 * @param packageJson - The parsed root package.json, which may be any JSON
 * value.
 * @returns The package manager. Throws if the field is missing, empty or not
 * a string, names another package manager, or has no exact version.
 */
export function detectPackageManager(packageJson: unknown): PackageManager {
  const field =
    typeof packageJson === 'object' && packageJson !== null && !Array.isArray(packageJson)
      ? (packageJson as Record<string, unknown>).packageManager
      : undefined;
  if (typeof field !== 'string' || field === '') {
    throw new Error(
      'The packageManager field in package.json is missing, empty or not a string. Set it to the package manager and version the project uses, such as "packageManager": "pnpm@<version>" or "packageManager": "yarn@<version>".',
    );
  }
  const match = PACKAGE_MANAGER_PATTERN.exec(field);
  if (match) {
    return match[1] as PackageManager;
  }
  // Reduced, the name is safe to show. With whitespace or control characters
  // around yarn or pnpm, the value is malformed, not another package manager.
  const name = toSafeText(field.split('@', 1)[0] as string);
  if (name !== 'yarn' && name !== 'pnpm') {
    throw new Error(`Unsupported packageManager '${name}' in package.json. Supported: yarn, pnpm.`);
  }
  throw new Error(
    `The packageManager field in package.json must be ${name}@<version>, with an exact SemVer version (URL specs are not supported), optionally followed by +<hash>. Set it to, for example, "packageManager": "${name}@<version>".`,
  );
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
 * package.json, which must be an array of strings if present.
 *
 * @param packageJson - The parsed root package.json.
 * @returns The patterns, or an empty array if there is no `workspaces` field.
 * Throws for any other value, such as the object form
 * (`{"packages": [...]}`).
 */
export function getPackageJsonWorkspacePatterns(packageJson: Record<string, unknown>): string[] {
  const { workspaces } = packageJson;
  if (workspaces === undefined) {
    return [];
  }
  if (typeof workspaces === 'object' && workspaces !== null && !Array.isArray(workspaces)) {
    throw new Error(
      'The workspaces field in package.json must be a list of strings. The object form, {"packages": [...]}, is not supported: make the packages list the value of workspaces.',
    );
  }
  return toPatterns(workspaces, 'The workspaces field in package.json');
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
 * Characters with a meaning in glob syntax. A pattern may use none of them,
 * apart from a leading `!` and a last segment that is exactly `*`.
 */
const GLOB_CHARACTERS = /[*?[\]{}()!\\]/u;

/**
 * Drops a leading `./` and trailing slashes from a directory pattern.
 *
 * @param pattern - The pattern, without a leading `!`.
 * @returns The directory, or `.` for the root (also for an empty pattern).
 */
function normalizeDir(pattern: string): string {
  // Trailing slashes go only after another character, so `/` stays and is
  // rejected as a path from the filesystem root, not taken as the root.
  const dir = pattern.replace(/^(?:\.\/)+/u, '').replace(/(?<=[^/])\/+$/u, '');
  return dir === '' ? '.' : dir;
}

/**
 * A parsed workspace pattern: one directory, or with `wildcard`, the
 * directories directly under `dir`.
 */
type ParsedPattern = { exclude: boolean; dir: string; wildcard: boolean };

/**
 * Parses a workspace pattern; README.md states the rule. A pattern is an
 * exact path (`packages/foo`) or a path whose last segment is `*`
 * (`packages/*`), either optionally negated by a leading `!`. A leading `./`
 * and trailing slashes are dropped; a pattern that is then empty or `.` names
 * the root.
 *
 * @param pattern - The workspace pattern.
 * @returns The parsed pattern. Throws for any other glob syntax, such as
 * `**`, `foo-*` or a `*` before the last segment, and for empty, `.` or `..`
 * segments.
 */
function parsePattern(pattern: string): ParsedPattern {
  const exclude = pattern.startsWith('!');
  const dir = normalizeDir(exclude ? pattern.slice(1) : pattern);
  if (dir === '.') {
    return { exclude, dir, wildcard: false };
  }
  const segments = dir.split('/');
  const wildcard = segments.at(-1) === '*';
  const literals = wildcard ? segments.slice(0, -1) : segments;
  const isSupported =
    literals.length > 0 &&
    literals.every(
      (segment) =>
        segment !== '' && segment !== '.' && segment !== '..' && !GLOB_CHARACTERS.test(segment),
    );
  if (!isSupported) {
    throw new Error(
      `Unsupported workspace pattern ${JSON.stringify(pattern)}. A pattern must be a directory path, such as packages/foo, or a directory path followed by /*, such as packages/*, optionally with a leading !. Other glob syntax, such as ** or a * anywhere else (a bare * included), is not supported.`,
    );
  }
  return { exclude, dir: literals.join('/'), wildcard };
}

/**
 * Tells whether the patterns name only the root: every pattern without a
 * leading `!` is `.`, `./` or empty, for example.
 *
 * @param patterns - The workspace patterns.
 * @returns True if no pattern names a directory other than the root.
 */
export function namesOnlyRoot(patterns: string[]): boolean {
  return patterns
    .filter((pattern) => !pattern.startsWith('!'))
    .every((pattern) => normalizeDir(pattern) === '.');
}

/**
 * Builds a matcher for workspace package directories. A directory matches if
 * any pattern without a leading `!` matches it and no pattern with one does,
 * wherever the `!` pattern is in the list. A pattern without a wildcard
 * matches only that directory. `<parent>/*` matches the directories directly
 * under `<parent>` whose names don't start with `.`, and `!<parent>/*`
 * excludes all of them, dot-named ones included.
 *
 * @param patterns - The workspace patterns. Throws if one is not supported
 * (see parsePattern).
 * @returns A function that tells whether a directory, relative to the
 * repository root and without a trailing slash (`.` for the root), is a
 * workspace package.
 */
export function createWorkspaceMatcher(patterns: string[]): (dir: string) => boolean {
  const parsed = patterns.map(parsePattern);
  const matchesAny = (dir: string, exclude: boolean): boolean => {
    const parent = path.posix.dirname(dir);
    const name = path.posix.basename(dir);
    return parsed.some(
      (pattern) =>
        pattern.exclude === exclude &&
        (pattern.wildcard
          ? pattern.dir === parent && (exclude || !name.startsWith('.'))
          : pattern.dir === dir),
    );
  };
  return (dir) => matchesAny(dir, false) && !matchesAny(dir, true);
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
