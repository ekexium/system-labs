import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { chmod, mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createInterface } from 'node:readline';
import test from 'node:test';

import { normalizeRawEvent, parseWorkerEnvelope, type WorkerEnvelope } from '../src/control/adapter-events.js';
import { projectPath } from '../src/control/paths.js';
import { SecretRedactor } from '../src/control/redaction.js';

function waitFor(events: WorkerEnvelope[], predicate: (event: WorkerEnvelope) => boolean): Promise<WorkerEnvelope> {
  const existing = events.find(predicate);
  if (existing !== undefined) return Promise.resolve(existing);
  return new Promise((resolve) => {
    const timer = setInterval(() => {
      const found = events.find(predicate);
      if (found !== undefined) { clearInterval(timer); resolve(found); }
    }, 5);
  });
}

test('secret redaction covers direct and URL-encoded credential values', () => {
  const secret = 'token/with+unsafe=value';
  const redactor = new SecretRedactor([{ access_token: secret }]);
  const result = redactor.redact(`direct=${secret} encoded=${encodeURIComponent(secret)}`);
  assert.doesNotMatch(result, /token|unsafe|value/);
  assert.equal(result, 'direct=<redacted> encoded=<redacted>');
});

test('adapter normalization preserves tool starts and results', () => {
  const start = parseWorkerEnvelope(JSON.stringify({
    protocolVersion: 1, timestamp: '2026-01-01T00:00:00Z', type: 'raw_event', phase: 'main', source: 'kimi',
    event: { type: 'tool.call.started', toolCallId: '1', name: 'Bash', args: { command: 'true' } },
  }));
  const end = parseWorkerEnvelope(JSON.stringify({
    protocolVersion: 1, timestamp: '2026-01-01T00:00:01Z', type: 'raw_event', phase: 'main', source: 'kimi',
    event: { type: 'tool.result', toolCallId: '1', isError: false },
  }));
  assert.equal(normalizeRawEvent(start)[0]?.type, 'tool_start');
  assert.equal(normalizeRawEvent(end)[0]?.type, 'tool_end');
  assert.equal(normalizeRawEvent(end)[0]?.isError, false);
});

test('Maka normalization preserves native tool starts and results', () => {
  const start = parseWorkerEnvelope(JSON.stringify({
    protocolVersion: 1, timestamp: '2026-01-01T00:00:00Z', type: 'raw_event', phase: 'main', source: 'maka',
    event: { type: 'tool_start', toolUseId: 'tool-1', toolName: 'Read', args: { path: 'src/lib.rs' } },
  }));
  const end = parseWorkerEnvelope(JSON.stringify({
    protocolVersion: 1, timestamp: '2026-01-01T00:00:01Z', type: 'raw_event', phase: 'main', source: 'maka',
    event: { type: 'tool_result', toolUseId: 'tool-1', isError: false, content: [] },
  }));
  assert.deepEqual(normalizeRawEvent(start)[0], {
    timestamp: '2026-01-01T00:00:00Z', phase: 'main', source: 'maka',
    type: 'tool_start', toolCallId: 'tool-1', toolName: 'Read', data: { path: 'src/lib.rs' },
  });
  assert.equal(normalizeRawEvent(end)[0]?.type, 'tool_end');
  assert.equal(normalizeRawEvent(end)[0]?.isError, false);
});

test('OMP normalization preserves root tools and native subagent lifecycle', () => {
  const start = parseWorkerEnvelope(JSON.stringify({
    protocolVersion: 1, timestamp: '2026-01-01T00:00:00Z', type: 'raw_event', phase: 'main', source: 'omp',
    event: { type: 'tool_execution_start', toolCallId: 'tool-1', toolName: 'task', args: { tasks: [] } },
  }));
  const child = parseWorkerEnvelope(JSON.stringify({
    protocolVersion: 1, timestamp: '2026-01-01T00:00:01Z', type: 'raw_event', phase: 'main', source: 'omp',
    event: { type: 'subagent_lifecycle', payload: { id: 'child-a', status: 'started' } },
  }));
  assert.deepEqual(normalizeRawEvent(start)[0], {
    timestamp: '2026-01-01T00:00:00Z', phase: 'main', source: 'omp', type: 'tool_start',
    toolCallId: 'tool-1', toolName: 'task', data: { tasks: [] },
  });
  assert.deepEqual(normalizeRawEvent(child)[0], {
    timestamp: '2026-01-01T00:00:01Z', phase: 'main', source: 'omp', type: 'subagent.started',
    data: { id: 'child-a', status: 'started' },
  });
});

test('Grok normalization preserves message tool blocks and native subagent lifecycle', () => {
  const tools = parseWorkerEnvelope(JSON.stringify({
    protocolVersion: 1, timestamp: '2026-01-01T00:00:00Z', type: 'raw_event', phase: 'main', source: 'grok',
    event: { type: 'assistant', message: { content: [{ type: 'tool_use', id: 'call-1', name: 'grep', input: { pattern: 'x' } }] } },
  }));
  const child = parseWorkerEnvelope(JSON.stringify({
    protocolVersion: 1, timestamp: '2026-01-01T00:00:01Z', type: 'raw_event', phase: 'main', source: 'grok',
    event: { type: 'subagent_lifecycle', status: 'completed', id: 'child-a' },
  }));
  assert.equal(normalizeRawEvent(tools)[0]?.type, 'tool_start');
  assert.equal(normalizeRawEvent(tools)[0]?.toolName, 'grep');
  assert.deepEqual(normalizeRawEvent(child)[0], {
    timestamp: '2026-01-01T00:00:01Z', phase: 'main', source: 'grok',
    type: 'subagent.completed', data: { type: 'subagent_lifecycle', status: 'completed', id: 'child-a' },
  });
});

test('mock worker delivers prompts, tool events, usage, postflight, and clean termination', async () => {
  const child = spawn(process.execPath, [projectPath('src/worker/worker.mjs')], {
    env: { ...process.env, BENCH_WORKER_CONFIG: JSON.stringify({ adapter: 'mock', model: 'mock/local', thinking: 'high' }) },
    stdio: ['pipe', 'pipe', 'pipe'],
  });
  const events: WorkerEnvelope[] = [];
  const lines = createInterface({ input: child.stdout, crlfDelay: Infinity });
  lines.on('line', (line) => events.push(parseWorkerEnvelope(line)));
  await waitFor(events, (event) => event.type === 'ready');
  child.stdin.write(`${JSON.stringify({ type: 'run_main', prompt: 'fixture' })}\n`);
  await waitFor(events, (event) => event.type === 'state' && event.phase === 'main');
  child.stdin.write(`${JSON.stringify({ type: 'run_postflight', prompt: 'fixture-postflight' })}\n`);
  await waitFor(events, (event) => event.type === 'state' && event.phase === 'postflight');
  child.stdin.write(`${JSON.stringify({ type: 'close' })}\n`);
  await waitFor(events, (event) => event.type === 'done');
  child.stdin.end();
  const exitCode = await new Promise<number | null>((resolve) => child.once('close', resolve));
  assert.equal(exitCode, 0);
  assert.equal(events.filter((event) => event.type === 'final').length, 2);
  assert.equal(events.filter((event) => event.type === 'usage').length, 2);
  const normalized = events.flatMap(normalizeRawEvent);
  assert.ok(normalized.some((event) => event.type === 'tool_start'));
  assert.ok(normalized.some((event) => event.type === 'tool_end'));
});

test('Codex worker freezes the last agent message when the turn completes', async () => {
  const root = await mkdtemp(join(tmpdir(), 'tikv-19891-codex-test-'));
  try {
    await mkdir(join(root, 'tikv'));
    const codex = join(root, 'codex');
    await writeFile(codex, `#!/bin/sh
case " $* " in
  *" resume "*)
    printf '%s\\n' '{"type":"thread.started","thread_id":"thread-1"}'
    printf '%s\\n' '{"type":"turn.started"}'
    printf '%s\\n' '{"type":"item.completed","item":{"type":"agent_message","text":"CONFORMANCE_POSTFLIGHT_OK"}}'
    printf '%s\\n' '{"type":"turn.completed","usage":{"input_tokens":2,"output_tokens":1}}'
    ;;
  *)
    printf '%s\\n' '{"type":"thread.started","thread_id":"thread-1"}'
    printf '%s\\n' '{"type":"turn.started"}'
    printf '%s\\n' '{"type":"item.completed","item":{"type":"agent_message","text":"progress before tool"}}'
    printf '%s\\n' '{"type":"item.started","item":{"id":"tool-1","type":"command_execution"}}'
    printf '%s\\n' '{"type":"item.completed","item":{"id":"tool-1","type":"command_execution","status":"completed"}}'
    printf '%s\\n' '{"type":"item.completed","item":{"type":"agent_message","text":"CONFORMANCE_MAIN_OK"}}'
    printf '%s\\n' '{"type":"turn.completed","usage":{"input_tokens":2,"output_tokens":1}}'
    ;;
esac
`);
    await chmod(codex, 0o700);
    const child = spawn(process.execPath, [projectPath('src/worker/worker.mjs')], {
      env: {
        ...process.env,
        PATH: `${root}:${process.env.PATH ?? ''}`,
        BENCH_WORKSPACE_ROOT: root,
        BENCH_WORKER_CONFIG: JSON.stringify({ adapter: 'codex', model: 'gpt-5.6-sol', thinking: 'high' }),
      },
      stdio: ['pipe', 'pipe', 'pipe'],
    });
    const exitCode = new Promise<number | null>((resolve) => child.once('close', resolve));
    const events: WorkerEnvelope[] = [];
    const lines = createInterface({ input: child.stdout, crlfDelay: Infinity });
    lines.on('line', (line) => events.push(parseWorkerEnvelope(line)));
    await waitFor(events, (event) => event.type === 'ready');
    child.stdin.write(`${JSON.stringify({ type: 'run_main', prompt: 'fixture' })}\n`);
    await waitFor(events, (event) => event.type === 'state' && event.phase === 'main');
    const mainFinals = events.filter((event) => event.type === 'final' && event.phase === 'main');
    assert.deepEqual(mainFinals.map((event) => event.text), ['CONFORMANCE_MAIN_OK']);
    child.stdin.write(`${JSON.stringify({ type: 'run_postflight', prompt: 'fixture-postflight' })}\n`);
    await waitFor(events, (event) => event.type === 'state' && event.phase === 'postflight');
    child.stdin.write(`${JSON.stringify({ type: 'close' })}\n`);
    await waitFor(events, (event) => event.type === 'done');
    child.stdin.end();
    assert.equal(await exitCode, 0);
    assert.deepEqual(
      events.filter((event) => event.type === 'final').map((event) => event.text),
      ['CONFORMANCE_MAIN_OK', 'CONFORMANCE_POSTFLIGHT_OK'],
    );
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});
