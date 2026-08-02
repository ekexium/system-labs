import assert from 'node:assert/strict';
import { chmod, mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

import { stageAuthentication } from '../src/control/auth.js';
import type { AgentDefinition } from '../src/shared/types.js';

const PI_AGENT: AgentDefinition = {
  id: 'pi-deepseek-v4-flash',
  adapter: 'pi',
  model: 'deepseek/deepseek-v4-flash',
  supportedThinking: ['high', 'max'],
};

test('authentication install normalizes only the staged provider directory as node', async () => {
  const root = await mkdtemp(join(tmpdir(), 'tikv-19891-auth-test-'));
  const fakeHome = join(root, 'home');
  const fakeBin = join(root, 'bin');
  const dockerLog = join(root, 'docker-args.log');
  const originalHome = process.env.HOME;
  const originalPath = process.env.PATH;
  const originalLog = process.env.DOCKER_ARGS_LOG;

  try {
    await mkdir(join(fakeHome, '.pi/agent'), { recursive: true });
    await mkdir(fakeBin);
    await writeFile(join(fakeHome, '.pi/agent/auth.json'), '{"deepseek":{"key":"secret"}}\n');
    const fakeDocker = join(fakeBin, 'docker');
    await writeFile(
      fakeDocker,
      '#!/bin/sh\nprintf \'%s\\037\' "$@" >> "$DOCKER_ARGS_LOG"\nprintf \'\\n\' >> "$DOCKER_ARGS_LOG"\n',
    );
    await chmod(fakeDocker, 0o700);
    process.env.HOME = fakeHome;
    process.env.PATH = `${fakeBin}:${originalPath ?? ''}`;
    process.env.DOCKER_ARGS_LOG = dockerLog;

    const staged = await stageAuthentication(PI_AGENT);
    try {
      await staged.install('trial-container');
    } finally {
      await staged.dispose();
    }

    const calls = (await readFile(dockerLog, 'utf8'))
      .trim()
      .split('\n')
      .map((line) => line.split('\x1f').filter(Boolean));
    assert.equal(calls.length, 3);
    assert.equal(calls[0]?.[0], 'cp');
    assert.deepEqual(calls[1], [
      'exec', '--user', 'node', 'trial-container',
      'find', '/home/node/.pi', '-type', 'd', '-exec', 'chmod', '700', '{}', '+',
    ]);
    assert.deepEqual(calls[2], [
      'exec', '--user', 'node', 'trial-container',
      'find', '/home/node/.pi', '-type', 'f', '-exec', 'chmod', '600', '{}', '+',
    ]);
  } finally {
    if (originalHome === undefined) delete process.env.HOME;
    else process.env.HOME = originalHome;
    if (originalPath === undefined) delete process.env.PATH;
    else process.env.PATH = originalPath;
    if (originalLog === undefined) delete process.env.DOCKER_ARGS_LOG;
    else process.env.DOCKER_ARGS_LOG = originalLog;
    await rm(root, { recursive: true, force: true });
  }
});
