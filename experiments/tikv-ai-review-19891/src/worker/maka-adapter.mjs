import { pathToFileURL } from 'node:url';

import { emit } from './protocol.mjs';

const DEFAULT_MAKA_ROOT = '/opt/maka-agent';
const DEFAULT_WORKSPACE_ROOT = '/home/node/.config/Maka/workspaces/default';
const REQUIRED_TOOLS = ['Bash', 'Read', 'Write', 'Edit', 'Glob', 'Grep'];
const FORBIDDEN_TOOLS = new Set([
  'Automation', 'FetchURL', 'Skill', 'SkillSearch', 'WebSearch',
]);

export function splitMakaModel(model) {
  const separator = model.indexOf('/');
  if (separator < 1 || separator === model.length - 1) {
    throw new Error(`Maka model must be provider/model, got ${model}`);
  }
  return { providerType: model.slice(0, separator), modelId: model.slice(separator + 1) };
}

export function assertMakaThinking(config, thinkingVariantsForModel) {
  const { providerType, modelId } = splitMakaModel(config.model);
  const supported = [...thinkingVariantsForModel(providerType, modelId)];
  if (!supported.includes(config.thinking)) {
    throw new Error(
      `Maka ${config.model} does not support thinking=${config.thinking}; ` +
      `reported variants are ${JSON.stringify(supported)}; no fallback is allowed`,
    );
  }
  if (typeof config.connectionSlug !== 'string' || config.connectionSlug === '') {
    throw new Error('Maka adapter requires a non-empty connectionSlug');
  }
  return { providerType, modelId, supported };
}

export function filterMakaToolSurface(tools) {
  const removed = [];
  for (let index = tools.length - 1; index >= 0; index -= 1) {
    const name = tools[index]?.name;
    if (typeof name !== 'string') throw new Error('Maka exposed a tool without a string name');
    if (FORBIDDEN_TOOLS.has(name) || name.startsWith('mcp__')) {
      removed.push(name);
      tools.splice(index, 1);
    }
  }
  const names = new Set(tools.map((tool) => tool.name));
  const missing = REQUIRED_TOOLS.filter((name) => !names.has(name));
  if (missing.length > 0) throw new Error(`Maka required tools are missing: ${missing.join(', ')}`);
  return { enabled: [...names].sort(), removed: removed.sort() };
}

export function summarizeMakaUsage(events) {
  const usageEvents = events.filter((event) => event?.type === 'token_usage');
  if (usageEvents.length === 0) return undefined;
  const fields = [
    'input', 'output', 'cacheHitInput', 'cacheMissInput', 'cacheWriteInput',
    'reasoning', 'total', 'runtimeSteps', 'costUsd',
  ];
  const result = { eventCount: usageEvents.length };
  for (const field of fields) {
    const values = usageEvents.map((event) => event[field]).filter((value) => typeof value === 'number');
    if (values.length > 0) result[field] = values.reduce((sum, value) => sum + value, 0);
  }
  const last = usageEvents.at(-1);
  if (typeof last?.contextRemaining === 'number') result.contextRemaining = last.contextRemaining;
  return result;
}

async function loadMakaModules(root) {
  const module = (path) => import(pathToFileURL(`${root}/${path}`).href);
  const [run, bootstrap, thinking] = await Promise.all([
    module('packages/cli/dist/run-command.js'),
    module('packages/cli/dist/runtime-bootstrap.js'),
    module('packages/core/dist/model-thinking.js'),
  ]);
  return {
    runMakaTextCli: run.runMakaTextCli,
    createContext: bootstrap.createMakaCliRuntimeContext,
    thinkingVariantsForModel: thinking.thinkingVariantsForModel,
  };
}

function tapRuntime(runtime, observeEvent, observeSession) {
  return new Proxy(runtime, {
    get(target, property) {
      if (property === 'createSession') {
        return async (input) => {
          const session = await target.createSession(input);
          observeSession(session.id);
          return session;
        };
      }
      if (property === 'sendMessage') {
        return (sessionId, input) => (async function* tap() {
          observeSession(sessionId);
          for await (const event of target.sendMessage(sessionId, input)) {
            observeEvent(event);
            yield event;
          }
        }());
      }
      const value = Reflect.get(target, property, target);
      return typeof value === 'function' ? value.bind(target) : value;
    },
  });
}

export async function createMakaAdapter(config, overrides = {}) {
  const modules = overrides.modules ?? await loadMakaModules(process.env.MAKA_AGENT_ROOT ?? DEFAULT_MAKA_ROOT);
  const emitter = overrides.emit ?? emit;
  const workspaceRoot = process.env.MAKA_WORKSPACE_ROOT ?? DEFAULT_WORKSPACE_ROOT;
  const tikvWorkspace = process.env.BENCH_WORKSPACE_ROOT
    ? `${process.env.BENCH_WORKSPACE_ROOT}/tikv`
    : '/workspace/tikv';
  const resolved = assertMakaThinking(config, modules.thinkingVariantsForModel);
  let mainSessionId;

  async function phase(name, prompt) {
    const events = [];
    const stdout = [];
    const stderr = [];
    let invocation;
    let toolSurface;
    let observedSessionId;
    const observeSession = (sessionId) => {
      if (observedSessionId !== undefined && observedSessionId !== sessionId) {
        throw new Error(`Maka phase switched sessions: ${observedSessionId} -> ${sessionId}`);
      }
      observedSessionId = sessionId;
    };
    const args = [
      prompt, '--cwd', tikvWorkspace, '--connection', config.connectionSlug,
      '--model', resolved.modelId, '--thinking', config.thinking, '--yolo',
    ];
    if (name === 'postflight') {
      if (mainSessionId === undefined) throw new Error('Maka postflight has no main session to resume');
      args.push('--resume', mainSessionId);
    }
    emitter('state', {
      phase: name, source: 'maka', data: {
        kind: 'configured', connectionSlug: config.connectionSlug,
        providerType: resolved.providerType, modelId: resolved.modelId,
        thinking: config.thinking, mode: 'normal',
      },
    });
    const exitCode = await modules.runMakaTextCli(args, {
      workspaceRoot: () => workspaceRoot,
      processCwd: () => tikvWorkspace,
      stdinIsTTY: () => true,
      writeStdout: (text) => stdout.push(text),
      writeStderr: (text) => stderr.push(text),
      createContext: async (input) => {
        const nativeObserver = input.runtimeInvocationObserver;
        const context = await modules.createContext({
          ...input,
          runtimeInvocationObserver: async (result) => {
            await nativeObserver?.(result);
            invocation = result;
            observeSession(result.sessionId);
          },
        });
        toolSurface = filterMakaToolSurface(context.tools);
        return { ...context, runtime: tapRuntime(
          context.runtime,
          (event) => {
            events.push(event);
            emitter('raw_event', { phase: name, source: 'maka', event });
          },
          observeSession,
        ) };
      },
    });
    if (exitCode !== 0) throw new Error(`Maka ${name} exited ${exitCode}: ${stderr.join('').trim()}`);
    if (invocation?.status !== 'completed' || typeof invocation.finalOutput !== 'string' || invocation.finalOutput === '') {
      throw new Error(`Maka ${name} did not produce a completed InvocationResult`);
    }
    if (observedSessionId !== invocation.sessionId) throw new Error(`Maka ${name} session identity was not stable`);
    const expectedStdout = invocation.finalOutput.endsWith('\n')
      ? invocation.finalOutput
      : `${invocation.finalOutput}\n`;
    if (stdout.join('') !== expectedStdout) {
      throw new Error(`Maka ${name} stdout did not exactly match InvocationResult.finalOutput`);
    }
    if (name === 'main') mainSessionId = invocation.sessionId;
    else if (invocation.sessionId !== mainSessionId) throw new Error('Maka postflight did not resume the main session');
    const usage = summarizeMakaUsage(events);
    if (usage === undefined) throw new Error(`Maka ${name} emitted no token_usage event`);
    emitter('state', { phase: name, source: 'maka', data: {
      kind: 'invocation_result', invocationId: invocation.invocationId,
      sessionId: invocation.sessionId, status: invocation.status, toolSurface,
    } });
    emitter('final', { phase: name, source: 'maka', text: invocation.finalOutput });
    emitter('usage', { phase: name, source: 'maka', data: usage });
  }

  return {
    runMain: (prompt) => phase('main', prompt),
    runPostflight: (prompt) => phase('postflight', prompt),
    close: async () => {},
  };
}
