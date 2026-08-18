import assert from 'node:assert/strict';
import { mkdir, mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

import {
  createAgentSession,
  ModelRuntime,
  SessionManager,
  SettingsManager,
} from '@earendil-works/pi-coding-agent';

import { assertJudgeableFrozenAnswer } from '../src/control/judge-artifacts.js';
import {
  createJudgeResourceLoader,
  installExactJudgeSystemPrompt,
  parseGrokJudgeStdout,
  validateJudgeAssistantText,
} from '../src/control/judge.js';

test('Judge accepts a frozen answer even when later writeback failed', () => {
  assert.deepEqual(assertJudgeableFrozenAnswer({
    runId: 'run-1', kind: 'trial', status: 'failed',
    finalAnswer: 'answer', finalAnswerFrozenAt: '2026-08-18T09:00:50.039Z',
  }), { sourceRunStatus: 'failed', judgedDespiteFailure: true });
  assert.throws(() => assertJudgeableFrozenAnswer({
    runId: 'run-1', kind: 'trial', status: 'failed',
    finalAnswer: 'answer',
  }), /no frozen final answer/);
  assert.throws(() => assertJudgeableFrozenAnswer({
    runId: 'run-1', kind: 'trial', status: 'infrastructure_timeout',
    finalAnswer: 'answer', finalAnswerFrozenAt: '2026-08-18T09:00:50.039Z',
  }), /not a completed benchmark trial/);
});

test('Grok Judge prefers structuredOutput and falls back to text', () => {
  assert.equal(parseGrokJudgeStdout(JSON.stringify({
    text: '{"score":1,"explanation":"from text"}',
    structuredOutput: { score: 2, explanation: 'from structured' },
  })), '{"score":2,"explanation":"from structured"}');
  assert.equal(parseGrokJudgeStdout(JSON.stringify({
    text: '{"score":1,"explanation":"from text"}',
  })), '{"score":1,"explanation":"from text"}');
  assert.equal(parseGrokJudgeStdout('not-json'), 'not-json');
});

test('Judge retains terminal provider failure evidence when no assistant text exists', () => {
  assert.deepEqual(validateJudgeAssistantText(undefined, [{
    role: 'assistant', stopReason: 'error', errorMessage: 'usage limit reached', content: [],
  }]), {
    rawOutput: '',
    validationError: 'Judge returned no assistant text (stopReason=error, error=usage limit reached)',
  });
});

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

test('Judge installs the frozen prompt directly into its no-tool agent state', () => {
  const agent = { state: { systemPrompt: 'SDK-derived prompt with runtime context', tools: [] } };
  installExactJudgeSystemPrompt(agent, 'byte-exact frozen prompt\n');
  assert.equal(agent.state.systemPrompt, 'byte-exact frozen prompt\n');
  assert.deepEqual(agent.state.tools, []);
});

test('Judge low-level agent call sends the exact prompt without session cwd suffix', async () => {
  const root = await mkdtemp(join(tmpdir(), 'tikv-19891-judge-agent-test-'));
  const cwd = join(root, 'workspace');
  const agentDir = join(root, 'agent');
  const systemPrompt = 'byte-exact frozen prompt\n';
  let modelRuntime: ModelRuntime | undefined;
  let session: Awaited<ReturnType<typeof createAgentSession>>['session'] | undefined;
  try {
    await Promise.all([mkdir(cwd), mkdir(agentDir)]);
    modelRuntime = await ModelRuntime.create({
      authPath: join(agentDir, 'auth.json'),
      modelsPath: join(agentDir, 'models.json'),
    });
    const model = modelRuntime.getModel('openai-codex', 'gpt-5.6-sol');
    assert.ok(model);
    const settingsManager = SettingsManager.inMemory({ compaction: { enabled: false } });
    const resourceLoader = await createJudgeResourceLoader({ cwd, agentDir, settingsManager, systemPrompt });
    const created = await createAgentSession({
      cwd,
      agentDir,
      modelRuntime,
      model,
      thinkingLevel: 'max',
      noTools: 'all',
      resourceLoader,
      settingsManager,
      sessionManager: SessionManager.inMemory(cwd),
    });
    session = created.session;
    const activeSession = created.session;
    installExactJudgeSystemPrompt(activeSession.agent, systemPrompt);
    let observedSystemPrompt: string | undefined;
    const message = {
      role: 'assistant' as const,
      content: [{ type: 'text' as const, text: '{}' }],
      api: model.api,
      provider: model.provider,
      model: model.id,
      usage: {
        input: 1, output: 1, cacheRead: 0, cacheWrite: 0, totalTokens: 2,
        cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, total: 0 },
      },
      stopReason: 'stop' as const,
      timestamp: Date.now(),
    };
    activeSession.agent.streamFunction = (async (
      _model: Parameters<typeof activeSession.agent.streamFunction>[0],
      context: Parameters<typeof activeSession.agent.streamFunction>[1],
    ) => {
      observedSystemPrompt = context.systemPrompt;
      return {
        async *[Symbol.asyncIterator]() {
          yield { type: 'start' as const, partial: { ...message, content: [] } };
          yield { type: 'done' as const, reason: 'stop' as const, message };
        },
        result: async () => message,
      };
    }) as unknown as typeof activeSession.agent.streamFunction;
    await activeSession.agent.prompt('judge input');
    assert.equal(observedSystemPrompt, systemPrompt);
  } finally {
    session?.dispose();
    await rm(root, { recursive: true, force: true });
  }
});
