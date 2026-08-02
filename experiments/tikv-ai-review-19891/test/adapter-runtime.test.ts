import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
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
