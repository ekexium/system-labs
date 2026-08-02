import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import test from 'node:test';

import { projectPath } from '../src/control/paths.js';

const execFileAsync = promisify(execFile);

test('CLI help exposes only atomic run and judge commands', async () => {
  const { stdout } = await execFileAsync(process.execPath, [projectPath('dist/src/cli.js'), '--help'], {
    encoding: 'utf8',
  });
  assert.match(stdout, /bench run/);
  assert.match(stdout, /bench judge/);
  assert.doesNotMatch(stdout, /run-all|repeat|aggregate/);
});

test('run command validates its one-trial selection before starting', async () => {
  await assert.rejects(
    execFileAsync(process.execPath, [projectPath('dist/src/cli.js'), 'run'], {
      encoding: 'utf8',
    }),
    (error: unknown) => {
      assert.equal(typeof error, 'object');
      assert.match(String((error as { stderr?: string }).stderr), /Missing required --case/);
      return true;
    },
  );
});
