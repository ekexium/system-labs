#!/usr/bin/env node
import { createInterface } from 'node:readline';

const expectedTools = 'read,bash,edit,write,glob,grep,task,todo';
const toolsIndex = process.argv.indexOf('--tools');
const configIndex = process.argv.indexOf('--config');
if (toolsIndex < 0 || process.argv[toolsIndex + 1] !== expectedTools) {
  throw new Error(`unexpected OMP --tools arguments: ${JSON.stringify(process.argv.slice(2))}`);
}
if (configIndex < 0 || process.argv[configIndex + 1] !== '/opt/benchmark-worker/omp-benchmark-config.yml') {
  throw new Error(`unexpected OMP --config arguments: ${JSON.stringify(process.argv.slice(2))}`);
}
if (process.argv.filter((argument) => argument === '--config').length !== 1) {
  throw new Error(`OMP must load exactly one config overlay: ${JSON.stringify(process.argv.slice(2))}`);
}

let latest = null;
let promptCount = 0;
let subagents = [];
const sessionId = 'omp-session-1';
const tools = ['read', 'bash', 'edit', 'write', 'glob', 'grep', 'lsp', 'debug', 'eval', 'ast_edit', 'task', 'hub', 'todo'];

function send(value) { process.stdout.write(`${JSON.stringify(value)}\n`); }
function response(command, data) {
  send({ id: command.id, type: 'response', command: command.type, success: true, ...(data === undefined ? {} : { data }) });
}
function assistant(text) {
  return {
    role: 'assistant', content: [{ type: 'text', text }], stopReason: 'stop',
    provider: 'openai-codex', model: 'gpt-5.6-sol',
  };
}
function state() {
  return {
    model: { provider: 'openai-codex', id: 'gpt-5.6-sol' }, thinkingLevel: 'high',
    isStreaming: false, isCompacting: false, sessionId, queuedMessageCount: 0,
    dumpTools: tools.map((name) => ({ name, description: name, parameters: {} })),
  };
}

send({ type: 'extension_ui_request', id: 'ui-1', method: 'setWidget', widgetKey: 'autoresearch' });
send({ type: 'ready', protocolVersion: 1, supportedProtocolVersions: [1, 2], maxFrameBytes: 1048576, maxReassembledFrameBytes: 67108864 });

const lines = createInterface({ input: process.stdin, crlfDelay: Infinity });
for await (const line of lines) {
  if (line.trim() === '') continue;
  const command = JSON.parse(line);
  if (command.type === 'negotiate_protocol') response(command, { protocolVersion: 2 });
  else if (command.type === 'set_subagent_subscription') response(command, { level: command.level });
  else if (command.type === 'get_state') response(command, state());
  else if (command.type === 'get_subagents') response(command, { subagents });
  else if (command.type === 'get_session_stats') response(command, {
    sessionId, tokens: { input: promptCount * 10, output: promptCount * 4, reasoning: promptCount * 2, cacheRead: 0, cacheWrite: 0, total: promptCount * 16 }, cost: promptCount * 0.1,
  });
  else if (command.type === 'get_last_assistant_text') response(command, { text: latest });
  else if (command.type === 'prompt') {
    response(command, { agentInvoked: true });
    send({ type: 'agent_start' });
    if (String(command.message).includes('native task tool') || command.message === 'main') {
      send({ type: 'tool_execution_start', toolCallId: 'task-1', toolName: 'task', args: { tasks: [] } });
      subagents = ['child-a', 'child-b'].map((id, index) => ({
        id, index, agent: 'task', agentSource: 'bundled', status: 'running',
        resolvedModel: 'openai-codex/gpt-5.6-sol', requests: 1, tokens: 10, cost: 0.01, toolCount: 1,
      }));
      for (const child of subagents) send({ type: 'subagent_lifecycle', payload: { ...child, status: 'started' } });
      subagents = subagents.map((child) => ({ ...child, status: 'completed' }));
      for (const child of subagents) {
        send({ type: 'subagent_progress', payload: { index: child.index, agent: child.agent, task: 'inspect', progress: child } });
        send({ type: 'subagent_lifecycle', payload: child });
      }
      send({ type: 'tool_execution_end', toolCallId: 'task-1', toolName: 'task', isError: false, result: {} });
    }
    latest = command.message === 'postflight' ? 'CONFORMANCE_POSTFLIGHT_OK' : 'CONFORMANCE_MAIN_OK';
    promptCount += 1;
    send({ type: 'message_end', message: assistant(latest) });
    send({ type: 'agent_end', messages: [assistant(latest)], isTerminal: true });
  } else response(command);
}
