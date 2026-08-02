import assert from 'node:assert/strict';
import { mkdir, mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

import { SettingsManager } from '@earendil-works/pi-coding-agent';

import { createJudgeResourceLoader } from '../src/control/judge.js';

test('Judge resource loader installs the frozen prompt as an exact override', async () => {
  const root = await mkdtemp(join(tmpdir(), 'tikv-19891-judge-loader-test-'));
  const cwd = join(root, 'workspace');
  const agentDir = join(root, 'agent');
  const systemPrompt = 'fixed judge prompt\nwith an exact trailing newline\n';
  try {
    await Promise.all([mkdir(cwd), mkdir(agentDir)]);
    const loader = await createJudgeResourceLoader({
      cwd,
      agentDir,
      settingsManager: SettingsManager.inMemory(),
      systemPrompt,
    });
    assert.equal(loader.getSystemPrompt(), systemPrompt);
    assert.deepEqual(loader.getAppendSystemPrompt(), []);
    assert.deepEqual(loader.getAgentsFiles().agentsFiles, []);
    assert.deepEqual(loader.getSkills().skills, []);
    assert.deepEqual(loader.getExtensions().extensions, []);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});
