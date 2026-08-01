import assert from 'node:assert/strict';
import { mkdtemp, mkdir, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

import { captureGitState } from '../src/control/git-state.js';
import { runCommand } from '../src/control/subprocess.js';

test('Git state is scoped to the control subtree and captures untracked content', async () => {
  const root = await mkdtemp(join(tmpdir(), 'tikv-19891-git-'));
  try {
    await runCommand('git', ['init', '-q'], { cwd: root });
    await runCommand('git', ['config', 'user.name', 'Test'], { cwd: root });
    await runCommand('git', ['config', 'user.email', 'test@example.com'], { cwd: root });
    await mkdir(join(root, 'control'));
    await mkdir(join(root, 'unrelated'));
    await writeFile(join(root, 'control', 'tracked.txt'), 'before\n');
    await writeFile(join(root, 'unrelated', 'tracked.txt'), 'outside\n');
    await runCommand('git', ['add', '.'], { cwd: root });
    await runCommand('git', ['commit', '-qm', 'initial'], { cwd: root });

    await writeFile(join(root, 'unrelated', 'ignored-by-scope.txt'), 'outside change\n');
    let state = await captureGitState({ repositoryRoot: root, controlPath: 'control' });
    assert.equal(state.dirty, false);

    await writeFile(join(root, 'control', 'tracked.txt'), 'after\n');
    await writeFile(join(root, 'control', 'new.txt'), 'new\n');
    state = await captureGitState({ repositoryRoot: root, controlPath: 'control' });

    assert.equal(state.dirty, true);
    assert.match(state.patch, /-before/);
    assert.match(state.patch, /\+after/);
    assert.match(state.patch, /\+new/);
    assert.equal(state.patchSha256.length, 64);
    assert.deepEqual(state.untrackedFiles.map((file) => file.path), ['control/new.txt']);
    assert.doesNotMatch(state.patch, /outside change/);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});
