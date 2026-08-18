import { readFile } from 'node:fs/promises';

import { emit, runJsonlProcess } from './protocol.mjs';

const GROK_TOOLS = [
  'run_terminal_cmd', 'read_file', 'search_replace', 'list_dir', 'grep',
  'todo_write', 'task', 'get_task_output', 'kill_task', 'wait_tasks', 'write',
];
const GROK_REMOVED_TOOLS = [
  'search_tool', 'use_tool', 'scheduler_create', 'scheduler_delete', 'scheduler_list',
  'monitor', 'workflow', 'enter_plan_mode', 'exit_plan_mode', 'ask_user_question',
  'image_gen', 'image_edit', 'image_to_video', 'reference_to_video',
];
const EXPECTED_MODEL_TOOLS = [
  'get_command_or_subagent_output', 'grep', 'kill_command_or_subagent', 'list_dir',
  'read_file', 'run_terminal_command', 'search_replace', 'spawn_subagent', 'todo_write', 'write',
];
const REPORTED_MODEL_KEYS = new Set(['grok-4.6', 'grok-4.6-build']);

function record(value) {
  return typeof value === 'object' && value !== null && !Array.isArray(value) ? value : undefined;
}

function array(value) { return Array.isArray(value) ? value : []; }

function decodedToolResult(content) {
  if (typeof content !== 'string') return content;
  try { return JSON.parse(content); } catch { return content; }
}

function textFromToolResult(content) {
  const decoded = decodedToolResult(content);
  if (typeof decoded === 'string') return decoded;
  const item = record(decoded);
  return typeof item?.text === 'string' ? item.text : undefined;
}

function taskResults(content) {
  const item = record(decodedToolResult(content));
  const multi = record(item?.MultiResult);
  return array(multi?.results).map(record).filter(Boolean);
}

function grokToolResultEvidence(content) {
  const text = textFromToolResult(content);
  return {
    startedId: text?.match(/(?:^|\n)subagent_id:\s*([0-9a-f-]{36})(?:\n|$)/)?.[1],
    startedType: text?.match(/(?:^|\n)type:\s*([^\n]+)(?:\n|$)/)?.[1],
    results: taskResults(content),
  };
}

function sameStringSet(actual, expected) {
  return actual.length === expected.length && [...actual].sort().join('\0') === [...expected].sort().join('\0');
}

export async function grokSubagentSummary(cwd, id) {
  const home = process.env.GROK_HOME ?? '/home/node/.grok';
  const root = `${home}/sessions/${encodeURIComponent(cwd)}/${id}/summary.json`;
  const parsed = JSON.parse(await readFile(root, 'utf8'));
  return {
    id: parsed?.info?.id,
    resolvedModel: parsed?.current_model_id,
    sessionKind: parsed?.session_kind,
    agent: parsed?.agent_name,
  };
}

export function createGrokAdapter(config) {
  if (config.connectionSlug !== 'official' || config.model !== 'grok-4.6' || config.thinking !== 'high') {
    throw new Error('Grok Build supports only the official xAI grok-4.6 plan at high effort');
  }
  const cwd = process.env.BENCH_WORKSPACE_ROOT ? `${process.env.BENCH_WORKSPACE_ROOT}/tikv` : '/workspace/tikv';
  let sessionId;

  async function phase(name, prompt) {
    let final;
    let completed = false;
    let usage;
    const children = new Map();
    const common = [
      '--verbatim', '--model', config.model, '--reasoning-effort', config.thinking,
      '--output-format', 'streaming-messages-json', '--tools', GROK_TOOLS.join(','),
      '--disallowed-tools', GROK_REMOVED_TOOLS.join(','), '--disable-web-search',
      '--no-memory', '--no-plan', '--always-approve', '--no-auto-update',
    ];
    const args = name === 'main'
      ? ['--single', prompt, ...common]
      : ['--resume', sessionId, '--single', prompt, ...common];

    await runJsonlProcess({
      command: process.env.GROK_COMMAND ?? 'grok', args, cwd, env: {}, source: 'grok', phase: name,
      onEvent(event) {
        if (event.type === 'system' && event.subtype === 'init') {
          if (typeof event.session_id !== 'string' || event.session_id === '') throw new Error('Grok init omitted session_id');
          const tools = array(event.tools).filter((tool) => typeof tool === 'string');
          const skills = array(event.skills).filter((skill) => typeof skill === 'string');
          if (event.model !== config.model || !sameStringSet(tools, EXPECTED_MODEL_TOOLS)) {
            throw new Error(`Unexpected Grok configuration: model=${String(event.model)} tools=${tools.join(',')}`);
          }
          if (array(event.mcp_servers).length !== 0) {
            throw new Error('Grok discovered MCP servers in the isolated home');
          }
          if (sessionId === undefined) {
            if (skills.length !== 0) throw new Error('Grok discovered skills in the isolated home before the first turn');
            sessionId = event.session_id;
          } else if (sessionId !== event.session_id) {
            throw new Error(`Grok resume changed session ${sessionId} to ${event.session_id}`);
          }
          emit('state', { phase: name, source: 'grok', data: {
            kind: 'configured', connectionSlug: config.connectionSlug, model: event.model,
            thinking: config.thinking, mode: 'default-subagents', sessionId,
            toolSurface: { enabled: tools, removed: GROK_REMOVED_TOOLS },
            skillSurface: { enabled: [] }, mcpServers: [], apiKeySource: event.apiKeySource,
          } });
        }

        const message = record(event.message);
        for (const value of array(message?.content)) {
          const block = record(value);
          if (block?.type !== 'tool_result') continue;
          const { startedId, startedType, results } = grokToolResultEvidence(block.content);
          if (startedId !== undefined && !children.has(startedId)) {
            children.set(startedId, { id: startedId, status: 'running', agent: startedType });
            emit('raw_event', { phase: name, source: 'grok', event: { type: 'subagent_lifecycle', status: 'started', id: startedId, agent: startedType } });
          }
          for (const result of results) {
            if (typeof result.task_id !== 'string') continue;
            const previous = children.get(result.task_id) ?? { id: result.task_id };
            const status = typeof result.status === 'string' ? result.status : 'unknown';
            children.set(result.task_id, { ...previous, status });
            emit('raw_event', { phase: name, source: 'grok', event: { type: 'subagent_lifecycle', status, id: result.task_id } });
          }
        }

        if (event.type === 'result') {
          if (event.subtype !== 'success' || typeof event.result !== 'string' || event.result === '') {
            throw new Error(`Grok result was not successful: ${String(event.subtype)}`);
          }
          if (event.session_id !== sessionId) throw new Error('Grok result session did not match init session');
          const modelKeys = Object.keys(record(event.modelUsage) ?? {});
          if (modelKeys.length === 0 || modelKeys.some((key) => !REPORTED_MODEL_KEYS.has(key))) {
            throw new Error(`Unexpected Grok usage model keys: ${modelKeys.join(',')}`);
          }
          final = event.result;
          usage = { usage: event.usage ?? null, modelUsage: event.modelUsage ?? null, numTurns: event.num_turns ?? null };
          completed = true;
        }
      },
    });

    if (!completed || final === undefined || sessionId === undefined) throw new Error('Grok exited without a successful result');
    const summarized = [];
    for (const child of children.values()) {
      const disk = await grokSubagentSummary(cwd, child.id);
      if (disk.id !== child.id || disk.sessionKind !== 'subagent' || disk.resolvedModel !== config.model) {
        throw new Error(`Grok child ${child.id} did not preserve the configured model`);
      }
      summarized.push({ ...child, agent: disk.agent ?? child.agent, resolvedModel: disk.resolvedModel });
    }
    emit('state', { phase: name, source: 'grok', data: {
      kind: 'subagent_summary', subagentCount: summarized.length, subagents: summarized,
    } });
    emit('final', { phase: name, text: final });
    emit('usage', { phase: name, source: 'grok', data: usage });
  }

  return {
    runMain: (prompt) => phase('main', prompt),
    runPostflight: (prompt) => phase('postflight', prompt),
    close: async () => {},
  };
}
