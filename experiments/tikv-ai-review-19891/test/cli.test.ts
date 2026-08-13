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

test('conformance requires one of the two fixed cases before starting', async () => {
  await assert.rejects(
    execFileAsync(process.execPath, [projectPath('dist/src/conformance-cli.js'), '--agent', 'mock-agent', '--thinking', 'high'], {
      encoding: 'utf8',
    }),
    (error: unknown) => {
      assert.equal(typeof error, 'object');
      assert.match(String((error as { stderr?: string }).stderr), /Missing required --case/);
      return true;
    },
  );

  await assert.rejects(
    execFileAsync(process.execPath, [
      projectPath('dist/src/conformance-cli.js'),
      '--case', 'arbitrary-case',
      '--agent', 'mock-agent',
      '--thinking', 'high',
    ], { encoding: 'utf8' }),
    (error: unknown) => {
      assert.equal(typeof error, 'object');
      assert.match(String((error as { stderr?: string }).stderr), /Unknown case: arbitrary-case/);
      return true;
    },
  );
});

test('conformance rejects unknown flags instead of silently running a provider call', async () => {
  await assert.rejects(
    execFileAsync(process.execPath, [
      projectPath('dist/src/conformance-cli.js'), '--case', 'commit-review',
      '--agent', 'mock-agent', '--thinking', 'high', '--mock', 'true',
    ], { encoding: 'utf8' }),
    (error: unknown) => {
      assert.equal(typeof error, 'object');
      assert.match(String((error as { stderr?: string }).stderr), /Unknown argument: --mock/);
      return true;
    },
  );
});
