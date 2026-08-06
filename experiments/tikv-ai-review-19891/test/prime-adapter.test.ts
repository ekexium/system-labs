import assert from 'node:assert/strict';
import { mkdir, mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import test from 'node:test';

import { projectPath } from '../src/control/paths.js';

interface PrimeAdapterModule {
  PrimePhaseTracker: new (phase: 'main' | 'postflight') => {
    finalText?: string; activeChildCount: number;
    observe(event: unknown): void; canCheckQuiescence(): boolean;
    summary(): { subagentCount: number; subagents: Array<{ id: string; status: string }> };
  };
  primeUsageDelta(after: unknown, before: unknown): Record<string, unknown>;
  createPrimeAdapter(config: { model: string; thinking: string }, overrides?: {
    emit(type: string, fields: Record<string, unknown>): void;
  }): Promise<{
    runMain(prompt: string): Promise<void>;
    runPostflight(prompt: string): Promise<void>;
    close(): Promise<void>;
  }>;
}

const prime = await import(pathToFileURL(projectPath('src/worker/prime-adapter.mjs')).href) as PrimeAdapterModule;

const assistant = (text: string) => ({
  role: 'assistant', content: [{ type: 'text', text }], stopReason: 'stop',
});

test('Prime tree quiescence rejects the early parent end and freezes the later answer', () => {
  const tracker = new prime.PrimePhaseTracker('main');
  tracker.observe({ type: 'message_end', message: assistant('early') });
  tracker.observe({ type: 'rlm_child_update', child: { id: 'a', status: 'running' } });
  tracker.observe({ type: 'rlm_child_update', child: { id: 'b', status: 'running' } });
  tracker.observe({ type: 'agent_end' });
  assert.equal(tracker.canCheckQuiescence(), false);
  tracker.observe({ type: 'rlm_child_update', child: { id: 'a', status: 'done' } });
  tracker.observe({ type: 'rlm_child_update', child: { id: 'b', status: 'done' } });
  assert.equal(tracker.activeChildCount, 0);
  assert.equal(tracker.canCheckQuiescence(), false);
  tracker.observe({ type: 'message_end', message: assistant('later') });
  tracker.observe({ type: 'agent_end' });
  assert.equal(tracker.canCheckQuiescence(), true);
  assert.equal(tracker.finalText, 'later');
  assert.deepEqual(tracker.summary(), {
    subagentCount: 2,
    subagents: [{ id: 'a', status: 'done' }, { id: 'b', status: 'done' }],
  });
});

test('Prime usage is a phase delta over cumulative native session stats', () => {
  assert.deepEqual(prime.primeUsageDelta(
    { tokens: { input: 14, output: 7, total: 21 }, cost: 0.4 },
    { tokens: { input: 10, output: 5, total: 15 }, cost: 0.25 },
  ), {
    tokens: { input: 4, output: 2, total: 6 }, cost: 0.15000000000000002,
    cumulative: { tokens: { input: 14, output: 7, total: 21 }, cost: 0.4 },
  });
});

test('Prime RPC adapter retains one session, compacts streams, and waits for both RLM children', async () => {
  const root = await mkdtemp(join(tmpdir(), 'tikv-19891-prime-test-'));
  const original = {
    command: process.env.PRIME_AGENT_COMMAND,
    root: process.env.PRIME_AGENT_ROOT,
    workspace: process.env.BENCH_WORKSPACE_ROOT,
  };
  const emitted: Array<{ type: string; fields: Record<string, unknown> }> = [];
  try {
    await mkdir(join(root, 'tikv'), { recursive: true });
    process.env.PRIME_AGENT_COMMAND = projectPath('test/fixtures/fake-prime-rpc.mjs');
    process.env.PRIME_AGENT_ROOT = join(root, 'prime-agent');
    process.env.BENCH_WORKSPACE_ROOT = root;
    const adapter = await prime.createPrimeAdapter({
      model: 'openai-codex/gpt-5.6-sol', thinking: 'high',
    }, { emit: (type, fields) => emitted.push({ type, fields }) });
    await adapter.runMain('main');
    await adapter.runPostflight('postflight');
    await adapter.close();

    assert.deepEqual(emitted.filter((event) => event.type === 'final').map((event) => event.fields.text), [
      'CONFORMANCE_MAIN_OK', 'CONFORMANCE_POSTFLIGHT_OK',
    ]);
    const configured = emitted.filter((event) => event.type === 'state' &&
      (event.fields.data as { kind?: string } | undefined)?.kind === 'configured');
    assert.deepEqual(configured.map((event) => (event.fields.data as { sessionId: string }).sessionId), [
      'prime-session-1', 'prime-session-1',
    ]);
    const summary = emitted.find((event) => event.type === 'state' &&
      (event.fields.data as { kind?: string } | undefined)?.kind === 'rlm_summary');
    assert.deepEqual((summary?.fields.data as { subagents: unknown[] }).subagents, [
      { id: 'child-a', status: 'done', sessionName: 'hash', repliedSinceTask: true },
      { id: 'child-b', status: 'done', sessionName: 'subject', repliedSinceTask: true },
    ]);
    const stream = emitted.find((event) => event.type === 'raw_event' &&
      (event.fields.event as { type?: string } | undefined)?.type === 'message_update');
    assert.equal('message' in (stream?.fields.event as object), false);
    assert.equal('partial' in ((stream?.fields.event as { assistantMessageEvent: object }).assistantMessageEvent), false);
  } finally {
    if (original.command === undefined) delete process.env.PRIME_AGENT_COMMAND;
    else process.env.PRIME_AGENT_COMMAND = original.command;
    if (original.root === undefined) delete process.env.PRIME_AGENT_ROOT;
    else process.env.PRIME_AGENT_ROOT = original.root;
    if (original.workspace === undefined) delete process.env.BENCH_WORKSPACE_ROOT;
    else process.env.BENCH_WORKSPACE_ROOT = original.workspace;
    await rm(root, { recursive: true, force: true });
  }
});
