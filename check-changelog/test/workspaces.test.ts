// SPDX-License-Identifier: Apache-2.0
//
// Run with: npm test (in check-changelog/)

import assert from 'node:assert/strict';
import { describe, it } from 'node:test';

import {
  createWorkspaceMatcher,
  detectPackageManager,
  findWorkspacePackages,
  getPackageDir,
  getPackageJsonWorkspacePatterns,
  getPnpmWorkspacePatterns,
  namesOnlyRoot,
} from '../scripts/workspaces.ts';

describe('detectPackageManager', () => {
  it('detects pnpm', () => {
    assert.equal(detectPackageManager({ packageManager: 'pnpm@12.26.0' }), 'pnpm');
  });

  it('detects Yarn', () => {
    assert.equal(detectPackageManager({ packageManager: 'yarn@4.16.0' }), 'yarn');
  });

  it('accepts a prerelease version and a hash', () => {
    assert.equal(detectPackageManager({ packageManager: 'pnpm@12.26.0+sha512.abc123' }), 'pnpm');
    assert.equal(detectPackageManager({ packageManager: 'yarn@4.0.0-rc.42' }), 'yarn');
    assert.equal(
      detectPackageManager({ packageManager: 'yarn@4.0.0-rc.42+sha224.0a1b' }),
      'yarn',
    );
    assert.equal(detectPackageManager({ packageManager: 'pnpm@1.0.0-0.rc-1.0a' }), 'pnpm');
  });

  const missing =
    /The packageManager field in package\.json is missing, empty or not a string\. Set it to .* "packageManager": "pnpm@<version>"/u;

  it('rejects a missing field', () => {
    assert.throws(() => detectPackageManager({}), missing);
  });

  it('rejects an empty field', () => {
    assert.throws(() => detectPackageManager({ packageManager: '' }), missing);
  });

  it('rejects a field that is not a string', () => {
    for (const packageManager of [42, null, true, ['pnpm@12.26.0'], { name: 'pnpm' }]) {
      assert.throws(() => detectPackageManager({ packageManager }), missing);
    }
  });

  it('rejects a package.json that is not an object', () => {
    for (const packageJson of [null, [], ['pnpm@12.26.0'], 'pnpm@12.26.0', 42]) {
      assert.throws(() => detectPackageManager(packageJson), missing);
    }
  });

  it('rejects a bare name or a version that is not exact', () => {
    for (const packageManager of [
      'pnpm',
      'pnpm@',
      'pnpm@12',
      'pnpm@12.26',
      'pnpm@^12.26.0',
      'pnpm@latest',
      'pnpm@12.26.0 ',
      'pnpm@12.26.0\n',
      'pnpm@12.26.0+',
      'pnpm@https://example.com/pnpm.tgz',
      'pnpm@012.26.0',
      'pnpm@12.026.0',
      'pnpm@12.26.0-',
      'pnpm@12.26.0-..',
      'pnpm@12.26.0-rc..1',
      'pnpm@1.0.0-01',
      'pnpm@1.0.0-rc.01',
      'pnpm@1.0.0+..',
      'pnpm@1.0.0+a..b',
      'pnpm@12.26.0\u0000',
      ' pnpm@12.26.0',
      '\npnpm@12.26.0',
    ]) {
      assert.throws(
        () => detectPackageManager({ packageManager }),
        /The packageManager field in package\.json must be pnpm@<version>, with an exact SemVer version \(URL specs are not supported\), optionally followed by \+<hash>\. Set it to, for example, "packageManager": "pnpm@<version>"\.$/u,
        packageManager,
      );
    }
    assert.throws(
      () => detectPackageManager({ packageManager: 'yarn' }),
      /must be yarn@<version>.*"packageManager": "yarn@<version>"/u,
    );
  });

  it('rejects any other package manager', () => {
    assert.throws(
      () => detectPackageManager({ packageManager: 'npm@11.0.0' }),
      /Unsupported packageManager 'npm' in package\.json\. Supported: yarn, pnpm\./u,
    );
  });

  it('keeps only [A-Za-z0-9._-] of the name in the error', () => {
    assert.throws(
      () => detectPackageManager({ packageManager: 'x\n::add-mask::secret@1.0.0' }),
      (error: Error) =>
        error.message ===
        "Unsupported packageManager 'xadd-masksecret' in package.json. Supported: yarn, pnpm.",
    );
  });
});

describe('getPackageJsonWorkspacePatterns', () => {
  it('reads the workspaces array', () => {
    assert.deepEqual(getPackageJsonWorkspacePatterns({ workspaces: ['packages/*'] }), [
      'packages/*',
    ]);
  });

  it('returns no patterns without a workspaces field', () => {
    assert.deepEqual(getPackageJsonWorkspacePatterns({}), []);
    assert.deepEqual(getPackageJsonWorkspacePatterns({ workspaces: [] }), []);
  });

  it('rejects the object form', () => {
    for (const workspaces of [{ packages: ['a/*'] }, {}]) {
      assert.throws(
        () => getPackageJsonWorkspacePatterns({ workspaces }),
        /^Error: The workspaces field in package\.json must be a list of strings\. The object form, \{"packages": \[\.\.\.\]\}, is not supported/u,
      );
    }
  });

  it('rejects any other value that is not a list', () => {
    for (const workspaces of [null, 'packages/*', 42, true]) {
      assert.throws(
        () => getPackageJsonWorkspacePatterns({ workspaces }),
        (error: Error) =>
          error.message === 'The workspaces field in package.json must be a list of strings.',
        String(workspaces),
      );
    }
  });

  it('rejects a pattern that is not a string', () => {
    assert.throws(
      () => getPackageJsonWorkspacePatterns({ workspaces: ['packages/*', 1] }),
      /The workspaces field in package\.json must be a list of strings\./u,
    );
  });
});

describe('getPnpmWorkspacePatterns', () => {
  it('reads the packages list', () => {
    assert.deepEqual(
      getPnpmWorkspacePatterns("packages:\n  - 'packages/*'\n  - '!packages/x'\n  - tools/cli\n"),
      ['packages/*', '!packages/x', 'tools/cli'],
    );
  });

  it('returns no patterns for a file without packages', () => {
    assert.deepEqual(getPnpmWorkspacePatterns('catalog:\n  react: ^19.0.0\n'), []);
  });

  it('returns no patterns for packages: []', () => {
    assert.deepEqual(getPnpmWorkspacePatterns('packages: []\n'), []);
  });

  it('returns no patterns for an empty file', () => {
    assert.deepEqual(getPnpmWorkspacePatterns(''), []);
    assert.deepEqual(getPnpmWorkspacePatterns('# comment only\n'), []);
  });

  it('rejects packages that is not a list of strings', () => {
    assert.throws(
      () => getPnpmWorkspacePatterns('packages: packages/*\n'),
      /The packages key in pnpm-workspace\.yaml must be a list of strings\./u,
    );
    assert.throws(
      () => getPnpmWorkspacePatterns('packages:\n  - a: b\n'),
      /must be a list of strings/u,
    );
  });

  it('rejects a file that is not a mapping', () => {
    assert.throws(() => getPnpmWorkspacePatterns('- packages/*\n'), /must be a mapping/u);
  });

  it('rejects invalid YAML', () => {
    assert.throws(() => getPnpmWorkspacePatterns('packages: [\n'));
  });
});

describe('namesOnlyRoot', () => {
  it('is true for patterns that name only the root', () => {
    assert.equal(namesOnlyRoot(['.']), true);
    assert.equal(namesOnlyRoot(['./', '', '!packages/*']), true);
  });

  it('is false for a pattern that names another directory', () => {
    assert.equal(namesOnlyRoot(['.', 'packages/*']), false);
    assert.equal(namesOnlyRoot(['packages/a']), false);
  });
});

describe('createWorkspaceMatcher', () => {
  it('matches * one level deep', () => {
    const matches = createWorkspaceMatcher(['packages/*']);
    assert.equal(matches('packages/a'), true);
    assert.equal(matches('packages/a/b'), false);
    assert.equal(matches('packages'), false);
    assert.equal(matches('other/a'), false);
  });

  it('matches * under a nested directory, with no default ignores', () => {
    const matches = createWorkspaceMatcher(['packages/group/*']);
    assert.equal(matches('packages/group/a'), true);
    assert.equal(matches('packages/group/test'), true);
    assert.equal(matches('packages/group'), false);
    assert.equal(matches('packages/a'), false);
  });

  it("doesn't match names that start with . with *", () => {
    const matches = createWorkspaceMatcher(['packages/*', '.config/tool']);
    assert.equal(matches('packages/.hidden'), false);
    assert.equal(matches('.config/tool'), true);
  });

  it('excludes names that start with . with !<dir>/*', () => {
    const matches = createWorkspaceMatcher(['packages/.hidden', 'tools/.x', '!packages/*']);
    assert.equal(matches('packages/.hidden'), false);
    assert.equal(matches('tools/.x'), true);
  });

  it('matches an exact path only', () => {
    const matches = createWorkspaceMatcher(['tools/cli']);
    assert.equal(matches('tools/cli'), true);
    assert.equal(matches('tools/cli/sub'), false);
    assert.equal(matches('tools/cl'), false);
    assert.equal(matches('tools'), false);
  });

  it('applies ! patterns wherever they are in the list', () => {
    for (const patterns of [
      ['packages/*', '!packages/x'],
      ['!packages/x', 'packages/*'],
    ]) {
      const matches = createWorkspaceMatcher(patterns);
      assert.equal(matches('packages/x'), false, patterns.join(', '));
      assert.equal(matches('packages/a'), true, patterns.join(', '));
    }
  });

  it('excludes the directories directly under one with a ! pattern ending in /*', () => {
    const matches = createWorkspaceMatcher(['packages/*', 'packages/grp/*', '!packages/grp/*']);
    assert.equal(matches('packages/grp'), true);
    assert.equal(matches('packages/grp/b'), false);
  });

  it('excludes only the directory a ! pattern without a wildcard names', () => {
    const matches = createWorkspaceMatcher(['packages/*', 'packages/grp/*', '!packages/grp']);
    assert.equal(matches('packages/grp'), false);
    assert.equal(matches('packages/grp/b'), true);
  });

  it('ignores a leading ./ and trailing slashes', () => {
    const matches = createWorkspaceMatcher(['./packages/*/', '!./packages/x/', 'tools//']);
    assert.equal(matches('packages/a'), true);
    assert.equal(matches('packages/x'), false);
    assert.equal(matches('tools'), true);
  });

  it('treats a pattern that is empty after normalizing as the root', () => {
    const matches = createWorkspaceMatcher(['./', '.', '', 'packages/*', '!']);
    assert.equal(matches('packages/a'), true);
    assert.equal(matches('.'), false);
    assert.equal(createWorkspaceMatcher(['.'])('.'), true);
  });

  it('matches nothing with only ! patterns', () => {
    assert.equal(createWorkspaceMatcher(['!packages/x'])('packages/a'), false);
  });

  it('rejects other glob syntax, naming the pattern', () => {
    for (const pattern of [
      '**',
      '*',
      '!*',
      './*',
      '*/',
      'packages/**',
      '!packages/**',
      'packages/*/**',
      'packages/*/*',
      '*/foo',
      'packages/foo-*',
      'packages/*-foo',
      'packages/?',
      'packages/[ab]',
      'packages/{a,b}',
      'packages/@(a|b)',
      'packages/+(a)',
      'packages/a\\*',
      '!!packages/a',
      'packages/!a',
      'packages//a',
      'packages/./a',
      'packages/../a',
      '../a',
      '/packages/a',
      '/',
      '//',
      './/',
      '!/',
      'packages/a!b',
    ]) {
      assert.throws(
        () => createWorkspaceMatcher(['packages/*', pattern]),
        (error: Error) =>
          error.message.startsWith(`Unsupported workspace pattern ${JSON.stringify(pattern)}. `) &&
          error.message.includes('such as packages/*'),
        pattern,
      );
    }
  });

  it('accepts names with characters that are literal in glob syntax', () => {
    const matches = createWorkspaceMatcher(['packages/@scope/*', 'tools/a+b', 'x/.y-z_1']);
    assert.equal(matches('packages/@scope/a'), true);
    assert.equal(matches('tools/a+b'), true);
    assert.equal(matches('x/.y-z_1'), true);
  });
});

describe('findWorkspacePackages', () => {
  const packageJsonPaths = [
    'package.json',
    'packages/a/package.json',
    'packages/grp/package.json',
    'packages/grp/b/package.json',
    'packages/excluded/package.json',
    'packages/a/node_modules/dep/package.json',
    'packages/a/schema-package.json',
    'tools/cli/package.json',
    'tools/other/package.json',
  ];

  it('keeps the directories with a package.json that the patterns match', () => {
    assert.deepEqual(
      findWorkspacePackages(
        ['!packages/excluded', 'packages/*', 'packages/grp/*', 'tools/cli'],
        packageJsonPaths,
      ),
      ['packages/a', 'packages/grp', 'packages/grp/b', 'tools/cli'],
    );
  });

  it('never includes the root or node_modules', () => {
    assert.deepEqual(findWorkspacePackages(['.', 'packages/a/node_modules/*'], packageJsonPaths), []);
  });

  it('rejects an unsupported pattern', () => {
    assert.throws(
      () => findWorkspacePackages(['packages/**'], packageJsonPaths),
      /Unsupported workspace pattern "packages\/\*\*"\./u,
    );
  });
});

describe('getPackageDir', () => {
  const packageDirs = ['packages/grp', 'packages/grp/b', 'packages/pub', 'tools/cli'];

  it('maps a file to the deepest package containing it', () => {
    assert.equal(getPackageDir('packages/grp/b/src/index.ts', packageDirs), 'packages/grp/b');
    assert.equal(getPackageDir('packages/grp/src/index.ts', packageDirs), 'packages/grp');
    assert.equal(getPackageDir('tools/cli/package.json', packageDirs), 'tools/cli');
  });

  it('matches whole path segments only', () => {
    assert.equal(getPackageDir('packages/pub-two/index.ts', packageDirs), null);
  });

  it('returns null for a file outside any package', () => {
    assert.equal(getPackageDir('README.md', packageDirs), null);
    assert.equal(getPackageDir('packages/index.ts', packageDirs), null);
  });
});
