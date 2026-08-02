import assert from 'node:assert/strict';
import { pathToFileURL } from 'node:url';
import test from 'node:test';

import { projectPath } from '../src/control/paths.js';

interface KimiPhaseState {
  accept(event: Record<string, unknown>): { readonly reason?: string; readonly error?: unknown } | undefined;
  finalText(): string;
  subagents(): readonly { readonly status?: string }[];
}

test('Kimi phase state ignores subagent text and turn completion', async () => {
  const module = await import(pathToFileURL(projectPath('src/worker/kimi-phase.mjs')).href) as {
    createKimiPhaseState(): KimiPhaseState;
  };
  const { createKimiPhaseState } = module;
  const state = createKimiPhaseState();

  state.accept({ type: 'turn.step.started', agentId: 'main' });
  state.accept({ type: 'assistant.delta', agentId: 'main', delta: 'progress' });
  state.accept({ type: 'subagent.spawned', agentId: 'main', subagentId: 'agent-0', subagentName: 'explore' });
  state.accept({ type: 'subagent.started', agentId: 'main', subagentId: 'agent-0' });
  state.accept({ type: 'turn.step.started', agentId: 'agent-0' });
  state.accept({ type: 'assistant.delta', agentId: 'agent-0', delta: 'subagent output' });
  assert.equal(state.accept({ type: 'turn.ended', agentId: 'agent-0', reason: 'completed' }), undefined);

  state.accept({ type: 'turn.step.started', agentId: 'main' });
  state.accept({ type: 'assistant.delta', agentId: 'main', delta: 'CONFORMANCE_MAIN_OK' });
  assert.deepEqual(state.accept({ type: 'turn.ended', agentId: 'main', reason: 'completed' }), {
    reason: 'completed',
    error: undefined,
  });
  assert.equal(state.finalText(), 'CONFORMANCE_MAIN_OK');
  assert.equal(state.subagents().length, 1);
  assert.equal(state.subagents()[0]?.status, 'completed');
});
