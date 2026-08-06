import { spawn } from 'node:child_process';
import { StringDecoder } from 'node:string_decoder';

import { assistantText, emit } from './protocol.mjs';
import { compactPiEvent } from './pi-events.mjs';

const DEFAULT_PRIME_ROOT = '/opt/prime-agent';
const DEFAULT_PRIME_COMMAND = '/opt/prime-agent/packages/coding-agent/dist/bundle/cli.js';
const TERMINAL_CHILD_STATUSES = new Set(['done', 'error', 'cancelled']);
const ACTIVE_CHILD_STATUSES = new Set(['queued', 'running']);
const SAFE_SKILLS = [
  'agent-message',
  'agent-observe',
  'attach-image',
  'compact',
  'edit',
  'goal',
  'refine',
  'rlm-heartbeat',
  'skill-creator',
];
const FORBIDDEN_SKILL_COMMANDS = new Set([
  'skill:linear', 'skill:notion', 'skill:prime-intellect', 'skill:websearch',
]);

function record(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value) ? value : undefined;
}

function exactModel(config) {
  const separator = config.model.indexOf('/');
  if (separator < 1 || separator === config.model.length - 1) {
    throw new Error(`Prime model must be provider/model, got ${config.model}`);
  }
  return { provider: config.model.slice(0, separator), model: config.model.slice(separator + 1) };
}

export class PrimePhaseTracker {
  constructor(phase) {
    this.phase = phase;
    this.sequence = 0;
    this.lastAgentEndSequence = -1;
    this.lastChildTerminalSequence = -1;
    this.children = new Map();
    this.finalText = undefined;
    this.finalMessage = undefined;
  }

  observe(event) {
    this.sequence += 1;
    if (event?.type === 'rlm_child_update') {
      const child = record(event.child);
      if (typeof child?.id !== 'string' || typeof child.status !== 'string') {
        throw new Error('Prime emitted an invalid rlm_child_update');
      }
      if (!ACTIVE_CHILD_STATUSES.has(child.status) && !TERMINAL_CHILD_STATUSES.has(child.status)) {
        throw new Error(`Prime emitted an unknown RLM child status: ${child.status}`);
      }
      this.children.set(child.id, {
        id: child.id,
        status: child.status,
        ...(typeof child.sessionName === 'string' ? { sessionName: child.sessionName } : {}),
        ...(typeof child.repliedSinceTask === 'boolean' ? { repliedSinceTask: child.repliedSinceTask } : {}),
      });
      if (TERMINAL_CHILD_STATUSES.has(child.status)) this.lastChildTerminalSequence = this.sequence;
    }
    if (event?.type === 'message_end') {
      const message = record(event.message);
      const text = assistantText(message);
      const hasToolCall = Array.isArray(message?.content) &&
        message.content.some((block) => block?.type === 'toolCall');
      if (text !== undefined && !hasToolCall && message?.stopReason !== 'error' && message?.stopReason !== 'aborted') {
        this.finalText = text;
        this.finalMessage = message;
      }
    }
    if (event?.type === 'agent_end') this.lastAgentEndSequence = this.sequence;
  }

  get activeChildCount() {
    return [...this.children.values()].filter((child) => ACTIVE_CHILD_STATUSES.has(child.status)).length;
  }

  canCheckQuiescence() {
    if (this.finalText === undefined || this.lastAgentEndSequence < 0 || this.activeChildCount !== 0) return false;
    return this.children.size === 0 || this.lastAgentEndSequence > this.lastChildTerminalSequence;
  }

  summary() {
    return {
      subagentCount: this.children.size,
      subagents: [...this.children.values()].sort((left, right) => left.id.localeCompare(right.id)),
    };
  }
}

function numericDelta(after, before, key) {
  const end = record(after)?.[key];
  const start = record(before)?.[key];
  return typeof end === 'number' ? end - (typeof start === 'number' ? start : 0) : undefined;
}

export function primeUsageDelta(after, before) {
  const afterRecord = record(after) ?? {};
  const beforeRecord = record(before) ?? {};
  const tokenKeys = ['input', 'output', 'cacheRead', 'cacheWrite', 'total'];
  const tokens = Object.fromEntries(tokenKeys.flatMap((key) => {
    const value = numericDelta(afterRecord.tokens, beforeRecord.tokens, key);
    return value === undefined ? [] : [[key, value]];
  }));
  const cost = numericDelta(afterRecord, beforeRecord, 'cost');
  return {
    tokens,
    ...(cost === undefined ? {} : { cost }),
    cumulative: afterRecord,
  };
}

class PrimeRpc {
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

    const root = process.env.PRIME_AGENT_ROOT ?? DEFAULT_PRIME_ROOT;
    const command = process.env.PRIME_AGENT_COMMAND ?? DEFAULT_PRIME_COMMAND;
    const tikvWorkspace = process.env.BENCH_WORKSPACE_ROOT
      ? `${process.env.BENCH_WORKSPACE_ROOT}/tikv`
      : '/workspace/tikv';
    const selected = exactModel(config);
    const args = [
      command,
      '--mode', 'rpc',
      '--cwd', tikvWorkspace,
      '--provider', selected.provider,
      '--model', selected.model,
      '--thinking', config.thinking,
      '--tools', 'ipython',
      '--offline',
      '--no-extensions',
      '--no-skills',
      '--no-prompt-templates',
      '--no-themes',
      '--no-context-files',
      '--session-dir', '/home/node/.prime/agent/sessions',
    ];
    for (const skill of SAFE_SKILLS) args.push('--skill', `${root}/packages/coding-agent/skills/${skill}`);
    const node = process.env.PRIME_AGENT_NODE ?? process.execPath;
    this.child = spawn(node, args, {
      cwd: tikvWorkspace,
      env: {
        ...process.env,
        PI_OFFLINE: '1',
        PI_SKIP_VERSION_CHECK: '1',
        PRIME_AGENT_CODING_AGENT_DIR: '/home/node/.prime/agent',
        PRIME_AGENT_SESSION_DIR: '/home/node/.prime/agent/sessions',
        PRIME_AGENT_KERNEL_PYTHON: '/opt/prime-kernel/bin/python',
      },
      stdio: ['pipe', 'pipe', 'pipe'],
    });
    this.exit = new Promise((resolve) => this.child.once('close', (code, signal) => resolve({ code, signal })));
    this.child.once('error', (error) => this.fail(error));
    this.child.stderr.setEncoding('utf8');
    this.child.stderr.on('data', (chunk) => {
      this.stderr += chunk;
      process.stderr.write(`[prime] ${chunk}`);
    });
    this.attachJsonl(this.child.stdout);
    this.child.once('close', (code, signal) => {
      this.closed = true;
      if (code !== 0) this.fail(new Error(`Prime Agent exited ${code ?? signal}: ${this.stderr.trim()}`));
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
    let event;
    try { event = JSON.parse(line); }
    catch (error) { this.fail(new Error(`Invalid Prime RPC JSONL: ${String(error)}; line=${line.slice(0, 500)}`)); return; }
    if (event?.type === 'response' && typeof event.id === 'string') {
      const pending = this.pending.get(event.id);
      if (pending !== undefined) {
        this.pending.delete(event.id);
        if (event.success === true) pending.resolve(event.data);
        else pending.reject(new Error(`Prime RPC ${event.command} failed: ${String(event.error)}`));
      }
      return;
    }
    const compacted = compactPiEvent(event);
    this.emitter('raw_event', { phase: this.currentPhase, source: 'prime', event: compacted });
    try { this.currentTracker?.observe(event); }
    catch (error) { this.fail(error); return; }
    this.maybeSettlePhase();
  }

  fail(error) {
    const resolved = error instanceof Error ? error : new Error(String(error));
    for (const pending of this.pending.values()) pending.reject(resolved);
    this.pending.clear();
    this.phaseReject?.(resolved);
    this.phaseResolve = undefined;
    this.phaseReject = undefined;
  }

  request(type, fields = {}) {
    if (this.closed) return Promise.reject(new Error('Prime RPC process is closed'));
    const id = `bench-${this.nextRequestId++}`;
    return new Promise((resolve, reject) => {
      this.pending.set(id, { resolve, reject });
      this.child.stdin.write(`${JSON.stringify({ id, type, ...fields })}\n`);
    });
  }

  async initialize() {
    const [state, commands] = await Promise.all([
      this.request('get_state'),
      this.request('get_commands'),
    ]);
    this.assertState(state);
    const commandNames = new Set((record(commands)?.commands ?? []).flatMap((command) =>
      typeof command?.name === 'string' ? [command.name] : []));
    for (const forbidden of FORBIDDEN_SKILL_COMMANDS) {
      if (commandNames.has(forbidden)) throw new Error(`Prime exposed forbidden command ${forbidden}`);
    }
    for (const required of ['skill:agent-message', 'skill:agent-observe', 'skill:compact', 'skill:edit']) {
      if (!commandNames.has(required)) throw new Error(`Prime did not expose required command ${required}`);
    }
    const expectedCommands = new Set(SAFE_SKILLS.map((skill) => `skill:${skill}`));
    const unexpected = [...commandNames].filter((name) => !expectedCommands.has(name));
    const missing = [...expectedCommands].filter((name) => !commandNames.has(name));
    if (unexpected.length > 0 || missing.length > 0) {
      throw new Error(`Prime command surface mismatch: ${JSON.stringify({ unexpected, missing })}`);
    }
    return state;
  }

  assertState(value) {
    const state = record(value);
    const selected = exactModel(this.config);
    const model = record(state?.model);
    if (model?.provider !== selected.provider || model.id !== selected.model || state?.thinkingLevel !== this.config.thinking) {
      throw new Error(`Prime did not retain exact model/thinking selection: ${JSON.stringify({
        provider: model?.provider, model: model?.id, thinking: state?.thinkingLevel,
      })}`);
    }
    if (typeof state?.sessionId !== 'string' || state.sessionId === '') throw new Error('Prime did not report a session id');
    if (this.sessionId !== undefined && state.sessionId !== this.sessionId) {
      throw new Error(`Prime switched sessions: ${this.sessionId} -> ${state.sessionId}`);
    }
    this.sessionId = state.sessionId;
    return state;
  }

  emitConfigured(phase, state) {
    const selected = exactModel(this.config);
    this.emitter('state', { phase, source: 'prime', data: {
      kind: 'configured', provider: selected.provider, model: selected.model,
      thinking: this.config.thinking, mode: 'rlm', sessionId: state.sessionId,
      toolSurface: {
        enabled: ['ipython'],
        removed: ['linear', 'notion', 'prime-intellect', 'websearch', 'user-extensions', 'user-skills'],
      },
      skillSurface: { enabled: SAFE_SKILLS },
    } });
  }

  maybeSettlePhase() {
    const tracker = this.currentTracker;
    if (tracker === undefined || this.phaseResolve === undefined || !tracker.canCheckQuiescence() || this.quiescenceCheckInFlight) return;
    this.quiescenceCheckInFlight = true;
    void this.request('get_state').then((value) => {
      const state = this.assertState(value);
      const actions = record(state.sessionActions);
      const idle = state.isStreaming === false && state.isCompacting === false &&
        actions?.active === undefined && actions?.queuedCount === 0;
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
    const tracker = new PrimePhaseTracker(phase);
    this.currentTracker = tracker;
    const settled = new Promise((resolve, reject) => {
      this.phaseResolve = resolve;
      this.phaseReject = reject;
    });
    await this.request('prompt', { message: prompt });
    const result = await settled;
    const after = await this.request('get_session_stats');
    const text = result.tracker.finalText;
    if (typeof text !== 'string' || text === '') throw new Error(`Prime ${phase} completed without a final assistant message`);
    this.emitter('state', { phase, source: 'prime', data: {
      kind: 'rlm_summary', sessionId: this.sessionId, ...result.tracker.summary(),
    } });
    this.emitter('final', { phase, source: 'prime', text });
    this.emitter('usage', { phase, source: 'prime', data: primeUsageDelta(after, before) });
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
      throw new Error('Prime Agent RPC did not exit after stdin closed');
    }
    if (result.code !== 0) throw new Error(`Prime Agent exited ${result.code ?? result.signal}: ${this.stderr.trim()}`);
  }
}

export async function createPrimeAdapter(config, overrides = {}) {
  if (config.thinking !== 'high') {
    throw new Error(`Prime ${config.model} does not support benchmark thinking=${config.thinking}; no fallback is allowed`);
  }
  const rpc = new PrimeRpc(config, overrides.emit ?? emit);
  await rpc.initialize();
  return {
    runMain: (prompt) => rpc.runPhase('main', prompt),
    runPostflight: (prompt) => rpc.runPhase('postflight', prompt),
    close: () => rpc.close(),
  };
}
