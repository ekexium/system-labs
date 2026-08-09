import assert from 'node:assert/strict';
import { mkdir, mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import test from 'node:test';

import { projectPath } from '../src/control/paths.js';

interface OmpAdapterModule {
  OmpFrameDecoder: new (limit?: number) => { pushLine(line: string): unknown[] };
  OmpPhaseTracker: new (phase: 'main' | 'postflight') => {
    readonly finalText?: string; readonly activeChildCount: number;
    observe(event: unknown): void; canCheckQuiescence(): boolean;
    summary(): { subagentCount: number; subagents: Array<{ id?: string; status?: string }> };
  };
  ompUsageDelta(after: unknown, before: unknown): Record<string, unknown>;
  isBenignOmpUiEvent(event: unknown): boolean;
  createOmpAdapter(config: { model: string; thinking: string }, overrides?: {
    emit(type: string, fields: Record<string, unknown>): void;
  }): Promise<{
    runMain(prompt: string): Promise<void>;
    runPostflight(prompt: string): Promise<void>;
    close(): Promise<void>;
  }>;
}

const omp = await import(pathToFileURL(projectPath('src/worker/omp-adapter.mjs')).href) as OmpAdapterModule;

test('OMP protocol v2 decoder reassembles a lossless JSON frame and rejects interruption', () => {
  const logical = JSON.stringify({ type: 'message_end', message: { role: 'assistant', content: 'large' } });
  const bytes = Buffer.from(logical);
  const parts = [bytes.subarray(0, 17), bytes.subarray(17)];
  const decoder = new omp.OmpFrameDecoder(1024);
  assert.deepEqual(decoder.pushLine(JSON.stringify({
    type: 'rpc_chunk', chunkId: 'one', index: 0, count: 2, byteLength: bytes.length, data: parts[0]?.toString('base64'),
  })), []);
  assert.deepEqual(decoder.pushLine(JSON.stringify({
    type: 'rpc_chunk', chunkId: 'one', index: 1, count: 2, byteLength: bytes.length, data: parts[1]?.toString('base64'),
  })), [JSON.parse(logical)]);
  const interrupted = new omp.OmpFrameDecoder();
  interrupted.pushLine(JSON.stringify({ type: 'rpc_chunk', chunkId: 'x', index: 0, count: 2, byteLength: 2, data: 'eA==' }));
  assert.throws(() => interrupted.pushLine('{}'), /interrupted/);
});

test('OMP quiescence waits for terminal children and a later terminal parent answer', () => {
  const tracker = new omp.OmpPhaseTracker('main');
  tracker.observe({ type: 'subagent_lifecycle', payload: { id: 'a', status: 'started' } });
  tracker.observe({ type: 'message_end', message: { role: 'assistant', content: [{ type: 'text', text: 'early' }], stopReason: 'stop' } });
  tracker.observe({ type: 'agent_end', isTerminal: true });
  assert.equal(tracker.canCheckQuiescence(), false);
  tracker.observe({ type: 'subagent_lifecycle', payload: { id: 'a', status: 'completed' } });
  assert.equal(tracker.canCheckQuiescence(), false);
  tracker.observe({ type: 'message_end', message: { role: 'assistant', content: [{ type: 'text', text: 'later' }], stopReason: 'stop' } });
  tracker.observe({ type: 'agent_end', isTerminal: true });
  assert.equal(tracker.canCheckQuiescence(), true);
  assert.equal(tracker.finalText, 'later');
});

test('OMP usage is a phase delta over native cumulative root stats', () => {
  assert.deepEqual(omp.ompUsageDelta(
    { tokens: { input: 14, output: 7, reasoning: 3, cacheRead: 2, cacheWrite: 1, total: 27 }, cost: 0.4 },
    { tokens: { input: 10, output: 5, reasoning: 1, cacheRead: 2, cacheWrite: 0, total: 18 }, cost: 0.25 },
  ), {
    tokens: { input: 4, output: 2, reasoning: 2, cacheRead: 0, cacheWrite: 1, total: 9 },
    cost: 0.15000000000000002,
    cumulative: { tokens: { input: 14, output: 7, reasoning: 3, cacheRead: 2, cacheWrite: 1, total: 27 }, cost: 0.4 },
  });
});

test('OMP permits only the built-in fire-and-forget autoresearch widget clear', () => {
  assert.equal(omp.isBenignOmpUiEvent({
    type: 'extension_ui_request', id: 'ui-1', method: 'setWidget', widgetKey: 'autoresearch',
  }), true);
  assert.equal(omp.isBenignOmpUiEvent({
    type: 'extension_ui_request', id: 'ui-2', method: 'setWidget', widgetKey: 'other',
  }), false);
  assert.equal(omp.isBenignOmpUiEvent({
    type: 'extension_ui_request', id: 'ui-3', method: 'setWidget', widgetKey: 'autoresearch', widgetLines: ['data'],
  }), false);
  assert.equal(omp.isBenignOmpUiEvent({
    type: 'extension_ui_request', id: 'ui-4', method: 'setWidget', widgetKey: 'autoresearch', widgetPlacement: 'aboveEditor',
  }), false);
  assert.equal(omp.isBenignOmpUiEvent({
    type: 'extension_ui_request', id: 'ui-5', method: 'input', title: 'input',
  }), false);
});

test('OMP adapter retains one session, default task tool, full child lifecycle, and postflight', async () => {
  const root = await mkdtemp(join(tmpdir(), 'tikv-19891-omp-test-'));
  const original = {
    command: process.env.OMP_COMMAND, runtime: process.env.OMP_RUNTIME,
    workspace: process.env.BENCH_WORKSPACE_ROOT,
  };
  const emitted: Array<{ type: string; fields: Record<string, unknown> }> = [];
  try {
    await mkdir(join(root, 'tikv'), { recursive: true });
    process.env.OMP_COMMAND = projectPath('test/fixtures/fake-omp-rpc.mjs');
    process.env.OMP_RUNTIME = process.execPath;
    process.env.BENCH_WORKSPACE_ROOT = root;
    const adapter = await omp.createOmpAdapter({
      model: 'openai-codex/gpt-5.6-sol', thinking: 'high',
    }, { emit: (type, fields) => emitted.push({ type, fields }) });
    await adapter.runMain('main');
    await adapter.runPostflight('postflight');
    await adapter.close();

    assert.deepEqual(emitted.filter((event) => event.type === 'final').map((event) => event.fields.text), [
      'CONFORMANCE_MAIN_OK', 'CONFORMANCE_POSTFLIGHT_OK',
    ]);
    assert.equal(emitted.some((event) => event.type === 'raw_event' &&
      (event.fields.event as { method?: string } | undefined)?.method === 'setWidget'), true);
    const configured = emitted.filter((event) => event.type === 'state' &&
      (event.fields.data as { kind?: string } | undefined)?.kind === 'configured');
    assert.deepEqual(configured.map((event) => (event.fields.data as { sessionId: string }).sessionId), [sessionId, sessionId]);
    assert.equal((configured[0]?.fields.data as { toolSurface: { enabled: string[] } }).toolSurface.enabled.includes('task'), true);
    const summary = emitted.find((event) => event.type === 'state' &&
      (event.fields.data as { kind?: string } | undefined)?.kind === 'task_summary');
    assert.deepEqual((summary?.fields.data as { subagents: unknown[] }).subagents, [
      { id: 'child-a', status: 'completed', agent: 'task', agentSource: 'bundled', resolvedModel: 'openai-codex/gpt-5.6-sol', resolvedModelIsFallback: undefined, requests: 1, tokens: 10, cost: 0.01, toolCount: 1, durationMs: undefined, sessionFile: undefined },
      { id: 'child-b', status: 'completed', agent: 'task', agentSource: 'bundled', resolvedModel: 'openai-codex/gpt-5.6-sol', resolvedModelIsFallback: undefined, requests: 1, tokens: 10, cost: 0.01, toolCount: 1, durationMs: undefined, sessionFile: undefined },
    ]);
  } finally {
    for (const [key, value] of Object.entries(original)) {
      const env = key === 'command' ? 'OMP_COMMAND' : key === 'runtime' ? 'OMP_RUNTIME' : 'BENCH_WORKSPACE_ROOT';
      if (value === undefined) delete process.env[env]; else process.env[env] = value;
    }
    await rm(root, { recursive: true, force: true });
  }
});

const sessionId = 'omp-session-1';
