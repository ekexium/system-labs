import { spawn } from 'node:child_process';
import { StringDecoder } from 'node:string_decoder';

import { assistantText, emit } from './protocol.mjs';
import { compactPiEvent } from './pi-events.mjs';

const DEFAULT_OMP_COMMAND = '/opt/omp-runtime/node_modules/@oh-my-pi/pi-coding-agent/dist/cli.js';
const TERMINAL_CHILD_STATUSES = new Set(['completed', 'failed', 'aborted']);
const REQUIRED_TOOLS = ['read', 'bash', 'edit', 'write', 'glob', 'grep', 'task', 'todo'];
const FORBIDDEN_TOOLS = new Set([
  'ask', 'browser', 'computer', 'github', 'manage_skill', 'memory_edit', 'recall',
  'reflect', 'retain', 'web_search',
]);
const DISABLED_EXTERNAL_SURFACES = [
  'fetch', 'web_search', 'browser', 'computer', 'github', 'ask', 'extensions',
  'skills', 'rules', 'mcp', 'prewalk', 'memory', 'autolearn',
];

function record(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value) ? value : undefined;
}

function exactModel(config) {
  const separator = config.model.indexOf('/');
  if (separator < 1 || separator === config.model.length - 1) {
    throw new Error(`OMP model must be provider/model, got ${config.model}`);
  }
  return { provider: config.model.slice(0, separator), model: config.model.slice(separator + 1) };
}

function compactOmpEvent(event) {
  if (event?.type !== 'subagent_event') return compactPiEvent(event);
  const payload = record(event.payload);
  return payload === undefined ? event : { ...event, payload: { ...payload, event: compactPiEvent(payload.event) } };
}

export function isBenignOmpUiEvent(event) {
  return event?.type === 'extension_ui_request' &&
    typeof event.id === 'string' &&
    event.method === 'setWidget' &&
    event.widgetKey === 'autoresearch' &&
    event.widgetLines === undefined &&
    event.widgetPlacement === undefined;
}

function numericDelta(after, before, key) {
  const end = record(after)?.[key];
  const start = record(before)?.[key];
  return typeof end === 'number' ? end - (typeof start === 'number' ? start : 0) : undefined;
}

export function ompUsageDelta(after, before) {
  const afterRecord = record(after) ?? {};
  const beforeRecord = record(before) ?? {};
  const tokenKeys = ['input', 'output', 'reasoning', 'cacheRead', 'cacheWrite', 'total'];
  const tokens = Object.fromEntries(tokenKeys.flatMap((key) => {
    const value = numericDelta(afterRecord.tokens, beforeRecord.tokens, key);
    return value === undefined ? [] : [[key, value]];
  }));
  const cost = numericDelta(afterRecord, beforeRecord, 'cost');
  return { tokens, ...(cost === undefined ? {} : { cost }), cumulative: afterRecord };
}

export class OmpFrameDecoder {
  constructor(maxReassembledFrameBytes = 64 * 1024 * 1024) {
    this.maxReassembledFrameBytes = maxReassembledFrameBytes;
    this.chunk = undefined;
  }

  setMaxReassembledFrameBytes(value) {
    if (!Number.isSafeInteger(value) || value <= 0) throw new Error(`Invalid OMP reassembly limit: ${value}`);
    this.maxReassembledFrameBytes = value;
  }

  pushLine(line) {
    let frame;
    try { frame = JSON.parse(line); }
    catch (error) { throw new Error(`Invalid OMP RPC JSONL: ${String(error)}; line=${line.slice(0, 500)}`); }
    if (frame?.type !== 'rpc_chunk') {
      if (this.chunk !== undefined) throw new Error('OMP RPC chunk sequence was interrupted');
      return [frame];
    }
    const { chunkId, index, count, byteLength, data } = frame;
    if (typeof chunkId !== 'string' || chunkId === '' || !Number.isSafeInteger(index) ||
        !Number.isSafeInteger(count) || count <= 0 || !Number.isSafeInteger(byteLength) ||
        byteLength < 0 || byteLength > this.maxReassembledFrameBytes || typeof data !== 'string' ||
        !/^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/.test(data)) {
      throw new Error('OMP emitted an invalid RPC chunk frame');
    }
    if (this.chunk === undefined) {
      if (index !== 0) throw new Error(`OMP RPC chunk sequence started at index ${index}`);
      this.chunk = { chunkId, count, byteLength, parts: [] };
    }
    const current = this.chunk;
    if (current.chunkId !== chunkId || current.count !== count || current.byteLength !== byteLength ||
        index !== current.parts.length || index >= count) {
      throw new Error('OMP emitted an inconsistent RPC chunk sequence');
    }
    current.parts.push(Buffer.from(data, 'base64'));
    if (current.parts.length < count) return [];
    this.chunk = undefined;
    const bytes = Buffer.concat(current.parts);
    if (bytes.length !== byteLength) {
      throw new Error(`OMP RPC reassembled ${bytes.length} bytes, expected ${byteLength}`);
    }
    let decoded;
    try { decoded = new TextDecoder('utf-8', { fatal: true }).decode(bytes); }
    catch (error) { throw new Error(`OMP RPC chunk payload is not UTF-8: ${String(error)}`); }
    try { return [JSON.parse(decoded)]; }
    catch (error) { throw new Error(`OMP RPC chunk payload is not JSON: ${String(error)}`); }
  }
}

export class OmpPhaseTracker {
  constructor(phase) {
    this.phase = phase;
    this.sequence = 0;
    this.lastTerminalAgentEnd = -1;
    this.lastChildTerminal = -1;
    this.finalText = undefined;
    this.children = new Map();
  }

  observe(event) {
    this.sequence += 1;
    if (event?.type === 'subagent_lifecycle') {
      const payload = record(event.payload);
      if (typeof payload?.id !== 'string' || typeof payload.status !== 'string') {
        throw new Error('OMP emitted an invalid subagent_lifecycle frame');
      }
      const previous = this.children.get(payload.id) ?? {};
      this.children.set(payload.id, { ...previous, ...payload });
      if (TERMINAL_CHILD_STATUSES.has(payload.status)) this.lastChildTerminal = this.sequence;
    } else if (event?.type === 'subagent_progress') {
      const payload = record(event.payload);
      const progress = record(payload?.progress);
      const id = typeof progress?.id === 'string' ? progress.id : undefined;
      if (id !== undefined) {
        const previous = this.children.get(id) ?? {};
        this.children.set(id, { ...previous, ...progress });
        if (typeof progress.status === 'string' && TERMINAL_CHILD_STATUSES.has(progress.status)) {
          this.lastChildTerminal = this.sequence;
        }
      }
    } else if (event?.type === 'message_end') {
      const message = record(event.message);
      const text = assistantText(message);
      const hasToolCall = Array.isArray(message?.content) && message.content.some((block) => block?.type === 'toolCall');
      if (text !== undefined && !hasToolCall && message?.stopReason !== 'error' && message?.stopReason !== 'aborted') {
        this.finalText = text;
      }
    } else if (event?.type === 'agent_end' && event.isTerminal !== false) {
      this.lastTerminalAgentEnd = this.sequence;
    }
  }

  mergeSnapshot(subagents) {
    for (const item of subagents) {
      if (typeof item?.id !== 'string') continue;
      const previous = this.children.get(item.id);
      if (previous !== undefined) this.children.set(item.id, { ...previous, ...item });
    }
  }

  get activeChildCount() {
    return [...this.children.values()].filter((child) => !TERMINAL_CHILD_STATUSES.has(child.status)).length;
  }

  canCheckQuiescence() {
    if (this.finalText === undefined || this.lastTerminalAgentEnd < 0 || this.activeChildCount !== 0) return false;
    return this.children.size === 0 || this.lastTerminalAgentEnd > this.lastChildTerminal;
  }

  summary() {
    const subagents = [...this.children.values()].map((child) => ({
      id: child.id,
      status: child.status,
      agent: child.agent,
      agentSource: child.agentSource,
      resolvedModel: child.resolvedModel,
      resolvedModelIsFallback: child.resolvedModelIsFallback,
      requests: child.requests,
      tokens: child.tokens,
      cost: child.cost,
      toolCount: child.toolCount,
      durationMs: child.durationMs,
      sessionFile: child.sessionFile,
    })).sort((left, right) => String(left.id).localeCompare(String(right.id)));
    return { subagentCount: subagents.length, subagents };
  }
}

class OmpRpc {
  constructor(config, emitter) {
    this.config = config;
    this.emitter = emitter;
    this.pending = new Map();
    this.nextRequestId = 1;
    this.currentPhase = 'main';
    this.currentTracker = undefined;
    this.phaseResolve = undefined;
    this.phaseReject = undefined;
    this.quiescenceCheckInFlight = false;
    this.closed = false;
    this.stderr = '';
    this.sessionId = undefined;
    this.toolNames = [];
    this.frameDecoder = new OmpFrameDecoder();

    const tikvWorkspace = process.env.BENCH_WORKSPACE_ROOT
      ? `${process.env.BENCH_WORKSPACE_ROOT}/tikv`
      : '/workspace/tikv';
    const selected = exactModel(config);
    const command = process.env.OMP_COMMAND ?? DEFAULT_OMP_COMMAND;
    const runtime = process.env.OMP_RUNTIME ?? 'bun';
    const args = [
      command,
      '--mode', 'rpc',
      '--cwd', tikvWorkspace,
      '--provider', selected.provider,
      '--model', selected.model,
      '--thinking', config.thinking,
      '--session-dir', '/home/node/.omp/agent/sessions',
      '--auto-approve',
      '--no-extensions',
      '--no-skills',
      '--no-rules',
      '--no-prewalk',
      '--no-title',
      '--tools', REQUIRED_TOOLS.join(','),
      '--config', '/opt/benchmark-worker/omp-benchmark-config.yml',
    ];
    this.child = spawn(runtime, args, {
      cwd: tikvWorkspace,
      env: {
        ...process.env,
        PI_CODING_AGENT_DIR: '/home/node/.omp/agent',
        PI_CODING_AGENT_SESSION_DIR: '/home/node/.omp/agent/sessions',
        PI_OFFLINE: '1',
        PI_SKIP_VERSION_CHECK: '1',
      },
      stdio: ['pipe', 'pipe', 'pipe'],
    });
    this.exit = new Promise((resolve) => this.child.once('close', (code, signal) => resolve({ code, signal })));
    this.ready = new Promise((resolve, reject) => { this.readyResolve = resolve; this.readyReject = reject; });
    this.child.once('error', (error) => this.fail(error));
    this.child.stderr.setEncoding('utf8');
    this.child.stderr.on('data', (chunk) => {
      this.stderr += chunk;
      process.stderr.write(`[omp] ${chunk}`);
    });
    this.attachJsonl(this.child.stdout);
    this.child.once('close', (code, signal) => {
      this.closed = true;
      if (code !== 0) this.fail(new Error(`OMP exited ${code ?? signal}: ${this.stderr.trim()}`));
    });
  }

  attachJsonl(stream) {
    const decoder = new StringDecoder('utf8');
    let pending = '';
    const consume = (text) => {
      pending += text;
      for (;;) {
        const newline = pending.indexOf('\n');
        if (newline < 0) return;
        const line = pending.slice(0, newline).replace(/\r$/, '');
        pending = pending.slice(newline + 1);
        if (line !== '') this.consumeLine(line);
      }
    };
    stream.on('data', (chunk) => consume(typeof chunk === 'string' ? chunk : decoder.write(chunk)));
    stream.on('end', () => {
      consume(decoder.end());
      if (pending !== '') this.consumeLine(pending.replace(/\r$/, ''));
    });
  }

  consumeLine(line) {
    let frames;
    try { frames = this.frameDecoder.pushLine(line); }
    catch (error) { this.fail(error); return; }
    for (const event of frames) this.consumeFrame(event);
  }

  consumeFrame(event) {
    if (event?.type === 'ready') {
      if (Array.isArray(event.supportedProtocolVersions) && event.supportedProtocolVersions.includes(2)) {
        this.frameDecoder.setMaxReassembledFrameBytes(event.maxReassembledFrameBytes);
        this.readyResolve?.(event);
        this.readyResolve = undefined;
        this.readyReject = undefined;
      } else this.fail(new Error('OMP RPC does not support lossless protocol v2'));
      return;
    }
    if (event?.type === 'response') {
      const pending = typeof event.id === 'string' ? this.pending.get(event.id) : undefined;
      if (pending !== undefined) {
        this.pending.delete(event.id);
        if (event.success === true) pending.resolve(event.data);
        else pending.reject(new Error(`OMP RPC ${event.command} failed: ${String(event.error)}`));
      } else if (event.success === false) {
        this.fail(new Error(`OMP RPC asynchronous ${event.command} failure: ${String(event.error)}`));
      }
      return;
    }
    if ((event?.type === 'extension_ui_request' && !isBenignOmpUiEvent(event)) ||
        event?.type === 'host_tool_call' || event?.type === 'host_uri_request') {
      this.fail(new Error(`OMP requested forbidden host interaction: ${event.type}`));
      return;
    }
    if (event?.type === 'extension_error') {
      this.fail(new Error(`OMP extension error: ${String(event.error)}`));
      return;
    }
    const compacted = compactOmpEvent(event);
    this.emitter('raw_event', { phase: this.currentPhase, source: 'omp', event: compacted });
    try { this.currentTracker?.observe(event); }
    catch (error) { this.fail(error); return; }
    this.maybeSettlePhase();
  }

  fail(error) {
    const resolved = error instanceof Error ? error : new Error(String(error));
    this.readyReject?.(resolved);
    this.readyResolve = undefined;
    this.readyReject = undefined;
    for (const pending of this.pending.values()) pending.reject(resolved);
    this.pending.clear();
    this.phaseReject?.(resolved);
    this.phaseResolve = undefined;
    this.phaseReject = undefined;
  }

  request(type, fields = {}, timeoutMs = 30_000) {
    if (this.closed) return Promise.reject(new Error('OMP RPC process is closed'));
    const id = `bench-${this.nextRequestId++}`;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(id);
        reject(new Error(`OMP RPC ${type} timed out: ${this.stderr.trim()}`));
      }, timeoutMs);
      timer.unref();
      this.pending.set(id, {
        resolve: (value) => { clearTimeout(timer); resolve(value); },
        reject: (error) => { clearTimeout(timer); reject(error); },
      });
      this.child.stdin.write(`${JSON.stringify({ id, type, ...fields })}\n`);
    });
  }

  assertState(value) {
    const state = record(value);
    const selected = exactModel(this.config);
    const model = record(state?.model);
    if (model?.provider !== selected.provider || model.id !== selected.model || state?.thinkingLevel !== this.config.thinking) {
      throw new Error(`OMP did not retain exact model/thinking selection: ${JSON.stringify({
        provider: model?.provider, model: model?.id, thinking: state?.thinkingLevel,
      })}`);
    }
    if (typeof state?.sessionId !== 'string' || state.sessionId === '') throw new Error('OMP did not report a session id');
    if (this.sessionId !== undefined && state.sessionId !== this.sessionId) {
      throw new Error(`OMP switched sessions: ${this.sessionId} -> ${state.sessionId}`);
    }
    this.sessionId = state.sessionId;
    const tools = Array.isArray(state.dumpTools) ? state.dumpTools.flatMap((tool) =>
      typeof tool?.name === 'string' ? [tool.name] : []) : [];
    for (const required of REQUIRED_TOOLS) {
      if (!tools.includes(required)) throw new Error(`OMP default tool surface omitted ${required}`);
    }
    const forbidden = tools.filter((name) => FORBIDDEN_TOOLS.has(name) || name.startsWith('mcp__'));
    if (forbidden.length > 0) throw new Error(`OMP exposed forbidden tools: ${forbidden.join(', ')}`);
    this.toolNames = tools;
    return state;
  }

  async initialize() {
    const timeout = new Promise((_, reject) => {
      const timer = setTimeout(() => reject(new Error(`OMP did not become ready: ${this.stderr.trim()}`)), 30_000);
      timer.unref();
    });
    await Promise.race([this.ready, timeout]);
    const negotiated = await this.request('negotiate_protocol', { protocolVersion: 2 });
    if (record(negotiated)?.protocolVersion !== 2) throw new Error('OMP did not negotiate RPC protocol v2');
    const subscribed = await this.request('set_subagent_subscription', { level: 'events' });
    if (record(subscribed)?.level !== 'events') throw new Error('OMP did not enable full subagent event forwarding');
    return this.assertState(await this.request('get_state'));
  }

  emitConfigured(phase, state) {
    const selected = exactModel(this.config);
    this.emitter('state', { phase, source: 'omp', data: {
      kind: 'configured', provider: selected.provider, model: selected.model,
      thinking: this.config.thinking, mode: 'default-task-capable', sessionId: state.sessionId,
      toolSurface: { enabled: this.toolNames, removed: DISABLED_EXTERNAL_SURFACES },
      taskPolicy: { batch: 'default', async: 'default', recursion: 'default', forced: false },
    } });
  }

  maybeSettlePhase() {
    const tracker = this.currentTracker;
    if (tracker === undefined || this.phaseResolve === undefined || !tracker.canCheckQuiescence() || this.quiescenceCheckInFlight) return;
    this.quiescenceCheckInFlight = true;
    void Promise.all([this.request('get_state'), this.request('get_subagents')]).then(([stateValue, childrenValue]) => {
      const state = this.assertState(stateValue);
      const subagents = record(childrenValue)?.subagents;
      if (!Array.isArray(subagents)) throw new Error('OMP get_subagents returned no subagent array');
      tracker.mergeSnapshot(subagents);
      const idle = state.isStreaming === false && state.isCompacting === false && state.queuedMessageCount === 0;
      if (idle && tracker.canCheckQuiescence()) {
        const resolve = this.phaseResolve;
        this.phaseResolve = undefined;
        this.phaseReject = undefined;
        resolve?.({ tracker, state });
      }
    }).catch((error) => this.fail(error)).finally(() => {
      this.quiescenceCheckInFlight = false;
      if (this.phaseResolve !== undefined) setTimeout(() => this.maybeSettlePhase(), 25);
    });
  }

  async runPhase(phase, prompt) {
    this.currentPhase = phase;
    const state = this.assertState(await this.request('get_state'));
    this.emitConfigured(phase, state);
    const before = await this.request('get_session_stats');
    const tracker = new OmpPhaseTracker(phase);
    this.currentTracker = tracker;
    const settled = new Promise((resolve, reject) => {
      this.phaseResolve = resolve;
      this.phaseReject = reject;
    });
    await this.request('prompt', { message: prompt });
    const result = await settled;
    const [after, latest] = await Promise.all([
      this.request('get_session_stats'), this.request('get_last_assistant_text'),
    ]);
    const text = result.tracker.finalText;
    const latestText = record(latest)?.text;
    if (typeof text !== 'string' || text === '') throw new Error(`OMP ${phase} completed without a final assistant message`);
    if (latestText !== text) throw new Error(`OMP ${phase} final answer did not match the session's latest assistant text`);
    this.emitter('state', { phase, source: 'omp', data: {
      kind: 'task_summary', sessionId: this.sessionId, ...result.tracker.summary(),
    } });
    this.emitter('final', { phase, source: 'omp', text });
    this.emitter('usage', { phase, source: 'omp', data: {
      root: ompUsageDelta(after, before), ...result.tracker.summary(),
    } });
    this.currentTracker = undefined;
  }

  async close() {
    if (!this.closed) this.child.stdin.end();
    const result = await Promise.race([
      this.exit,
      new Promise((resolve) => setTimeout(() => resolve({ timeout: true }), 10_000)),
    ]);
    if (result?.timeout === true) {
      this.child.kill('SIGTERM');
      throw new Error('OMP RPC did not exit after stdin closed');
    }
    if (result.code !== 0) throw new Error(`OMP exited ${result.code ?? result.signal}: ${this.stderr.trim()}`);
  }
}

export async function createOmpAdapter(config, overrides = {}) {
  if (config.model !== 'openai-codex/gpt-5.6-sol' || config.thinking !== 'high') {
    throw new Error(`OMP does not support benchmark selection ${config.model} thinking=${config.thinking}; no fallback is allowed`);
  }
  const rpc = new OmpRpc(config, overrides.emit ?? emit);
  await rpc.initialize();
  return {
    runMain: (prompt) => rpc.runPhase('main', prompt),
    runPostflight: (prompt) => rpc.runPhase('postflight', prompt),
    close: () => rpc.close(),
  };
}
