#!/usr/bin/env node
import { createInterface } from 'node:readline';
import { emit, runJsonlProcess } from './protocol.mjs';
import { createKimiAdapter } from './kimi-adapter.mjs';
import { createMakaAdapter } from './maka-adapter.mjs';
import { createOmpAdapter } from './omp-adapter.mjs';
import { createGrokAdapter } from './grok-adapter.mjs';
import { createPiAdapter } from './pi-adapter.mjs';
import { createPrimeAdapter } from './prime-adapter.mjs';

const config = JSON.parse(process.env.BENCH_WORKER_CONFIG ?? '{}');
const workspaceRoot = process.env.BENCH_WORKSPACE_ROOT ?? '/workspace';
const tikvWorkspace = `${workspaceRoot}/tikv`;
const offlineEnv = {
  CARGO_NET_OFFLINE: 'true', CARGO_HTTP_CHECK_REVOKE: 'false',
  GOPROXY: 'off', GOSUMDB: 'off', GONOSUMDB: '*', GOPRIVATE: '*',
  npm_config_offline: 'true', npm_config_audit: 'false', npm_config_fund: 'false',
  PIP_NO_INDEX: '1', PIP_DISABLE_PIP_VERSION_CHECK: '1',
  HOMEBREW_NO_AUTO_UPDATE: '1', DO_NOT_TRACK: '1', NO_COLOR: '1', TERM: 'dumb',
};
Object.assign(process.env, offlineEnv);

function codexAdapter() {
  let threadId;
  const common = ['--strict-config', '--ignore-user-config', '--ignore-rules', '--json',
    '--dangerously-bypass-approvals-and-sandbox', '--model', config.model,
    '--config', `model_reasoning_effort="${config.thinking}"`,
    '--config', 'project_doc_max_bytes=0'];
  async function phase(name, prompt) {
    let final;
    let finalEmitted = false;
    let turnCompleted = false;
    let usage;
    const args = name === 'main'
      ? ['exec', ...common, '--cd', tikvWorkspace, '--add-dir', workspaceRoot, prompt]
      : ['exec', 'resume', ...common, threadId, prompt];
    await runJsonlProcess({ command: 'codex', args, cwd: tikvWorkspace, env: offlineEnv, source: 'codex', phase: name,
      onEvent(event) {
        if (event.type === 'thread.started' && typeof event.thread_id === 'string') threadId = event.thread_id;
        if (event.type === 'item.completed' && event.item?.type === 'agent_message' && typeof event.item.text === 'string') {
          final = event.item.text;
        }
        if (event.type === 'turn.completed') {
          turnCompleted = true;
          usage = event.usage;
          if (final) { finalEmitted = true; emit('final', { phase: name, text: final }); }
        }
      },
    });
    if (name === 'main' && !threadId) throw new Error('Codex did not report a thread id');
    if (!turnCompleted) throw new Error('Codex did not report a completed turn');
    if (!final) throw new Error('Codex completed without a final agent message');
    if (!finalEmitted) throw new Error('Codex completed a turn without emitting its final answer');
    emit('usage', { phase: name, source: 'codex', data: usage ?? null });
  }
  return { runMain: (prompt) => phase('main', prompt), runPostflight: (prompt) => phase('postflight', prompt), close: async () => {} };
}

function mockAdapter() {
  async function phase(name, prompt) {
    emit('raw_event', { phase: name, source: 'mock', event: { type: 'tool_start', name: 'mock_read' } });
    await new Promise((resolve) => setTimeout(resolve, 20));
    emit('raw_event', { phase: name, source: 'mock', event: { type: 'tool_end', name: 'mock_read', isError: false } });
    const text = prompt.includes('CONFORMANCE_MAIN_OK') ? 'CONFORMANCE_MAIN_OK'
      : prompt.includes('CONFORMANCE_POSTFLIGHT_OK') ? 'CONFORMANCE_POSTFLIGHT_OK'
      : name === 'main' ? `mock final answer (${prompt.length} prompt bytes)` : `mock postflight (${prompt.length} prompt bytes)`;
    emit('final', { phase: name, text });
    emit('usage', { phase: name, source: 'mock', data: { inputTokens: prompt.length, outputTokens: text.length } });
  }
  return { runMain: (prompt) => phase('main', prompt), runPostflight: (prompt) => phase('postflight', prompt), close: async () => {} };
}

async function createAdapter() {
  if (config.adapter === 'pi') return createPiAdapter(config);
  if (config.adapter === 'codex') return codexAdapter();
  if (config.adapter === 'kimi-normal' || config.adapter === 'kimi-swarm') return createKimiAdapter(config);
  if (config.adapter === 'maka') return createMakaAdapter(config);
  if (config.adapter === 'prime') return createPrimeAdapter(config);
  if (config.adapter === 'omp') return createOmpAdapter(config);
  if (config.adapter === 'grok') return createGrokAdapter(config);
  if (config.adapter === 'mock') return mockAdapter();
  throw new Error(`Unsupported adapter: ${config.adapter}`);
}

let adapter;
try {
  adapter = await createAdapter();
  emit('ready', { data: { adapter: config.adapter, model: config.model, thinking: config.thinking } });
  const lines = createInterface({ input: process.stdin, crlfDelay: Infinity });
  for await (const line of lines) {
    if (line.trim() === '') continue;
    const command = JSON.parse(line);
    if (command.type === 'run_main') {
      await adapter.runMain(command.prompt);
      emit('state', { phase: 'main', data: { kind: 'phase_done' } });
    } else if (command.type === 'run_postflight') {
      await adapter.runPostflight(command.prompt);
      emit('state', { phase: 'postflight', data: { kind: 'phase_done' } });
    } else if (command.type === 'close') {
      await adapter.close();
      emit('done');
      process.exitCode = 0;
      break;
    } else throw new Error(`Unknown worker command: ${command.type}`);
  }
} catch (error) {
  emit('error', { message: error instanceof Error ? error.stack ?? error.message : String(error) });
  try { await adapter?.close(); } catch {}
  process.exitCode = 1;
}
