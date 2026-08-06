#!/usr/bin/env node
import { createInterface } from 'node:readline';

let phase = 0;
let tokens = 0;
const output = (value) => process.stdout.write(`${JSON.stringify(value)}\n`);
const response = (command, data) => output({
  id: command.id, type: 'response', command: command.type, success: true, ...(data === undefined ? {} : { data }),
});
const state = () => ({
  model: { provider: 'openai-codex', id: 'gpt-5.6-sol' },
  thinkingLevel: 'high', sessionId: 'prime-session-1', isStreaming: false, isCompacting: false,
  sessionActions: { queuedCount: 0, steering: [], followUps: [] },
});
const assistant = (text) => ({
  role: 'assistant', content: [{ type: 'text', text }], stopReason: 'stop',
  usage: { input: 1, output: 1, cacheRead: 0, cacheWrite: 0, totalTokens: 2 },
});

const lines = createInterface({ input: process.stdin, crlfDelay: Infinity });
for await (const line of lines) {
  if (line.trim() === '') continue;
  const command = JSON.parse(line);
  if (command.type === 'get_state') response(command, state());
  else if (command.type === 'get_commands') response(command, { commands: [
    'agent-message', 'agent-observe', 'attach-image', 'compact', 'edit', 'goal', 'refine', 'rlm-heartbeat', 'skill-creator',
  ].map((name) => ({ name: `skill:${name}`, source: 'skill', sourceInfo: {} })) });
  else if (command.type === 'get_session_stats') response(command, {
    sessionId: 'prime-session-1', tokens: { input: tokens, output: tokens / 2, cacheRead: 0, cacheWrite: 0, total: tokens * 1.5 }, cost: tokens / 1000,
  });
  else if (command.type === 'prompt') {
    phase += 1;
    response(command);
    output({ type: 'message_update', message: assistant('large cumulative snapshot'), assistantMessageEvent: {
      type: 'text_delta', delta: 'delta', partial: assistant('large cumulative snapshot'),
    } });
    if (phase === 1) {
      output({ type: 'tool_execution_start', toolCallId: 'tool-1', toolName: 'ipython', args: { code: '...' } });
      output({ type: 'tool_execution_end', toolCallId: 'tool-1', toolName: 'ipython', isError: false, result: { content: [] } });
      output({ type: 'message_end', message: assistant('premature parent answer') });
      output({ type: 'rlm_child_update', child: { id: 'child-a', sessionName: 'hash', label: 'hash', status: 'running', sessionDir: '/tmp/a' } });
      output({ type: 'rlm_child_update', child: { id: 'child-b', sessionName: 'subject', label: 'subject', status: 'running', sessionDir: '/tmp/b' } });
      output({ type: 'agent_end' });
      output({ type: 'rlm_child_update', child: { id: 'child-a', sessionName: 'hash', label: 'hash', status: 'done', sessionDir: '/tmp/a', repliedSinceTask: true } });
      output({ type: 'rlm_child_update', child: { id: 'child-b', sessionName: 'subject', label: 'subject', status: 'done', sessionDir: '/tmp/b', repliedSinceTask: true } });
      output({ type: 'message_end', message: assistant('CONFORMANCE_MAIN_OK') });
      output({ type: 'agent_end' });
      tokens = 20;
    } else {
      output({ type: 'message_end', message: assistant('CONFORMANCE_POSTFLIGHT_OK') });
      output({ type: 'agent_end' });
      tokens = 24;
    }
  } else {
    output({ id: command.id, type: 'response', command: command.type, success: false, error: 'unsupported fake command' });
  }
}
