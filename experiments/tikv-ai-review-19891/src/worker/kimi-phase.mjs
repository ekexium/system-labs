const MAIN_AGENT_ID = 'main';

export function createKimiPhaseState() {
  let currentText = '';
  const subagents = new Map();

  function updateSubagent(id, update) {
    subagents.set(id, { ...(subagents.get(id) ?? { id }), ...update });
  }

  return {
    accept(event) {
      if (event.type === 'turn.step.started' && event.agentId === MAIN_AGENT_ID) currentText = '';
      if (event.type === 'assistant.delta' && event.agentId === MAIN_AGENT_ID) currentText += event.delta;

      if (event.type === 'subagent.spawned') {
        updateSubagent(event.subagentId, {
          name: event.subagentName,
          spawnedAt: new Date().toISOString(),
          status: 'spawned',
        });
      }
      if (event.type === 'subagent.started') {
        updateSubagent(event.subagentId, { startedAt: new Date().toISOString(), status: 'started' });
      }
      if (event.type === 'subagent.completed' || event.type === 'subagent.failed' || event.type === 'subagent.suspended') {
        updateSubagent(event.subagentId, {
          endedAt: new Date().toISOString(),
          status: event.type.slice('subagent.'.length),
        });
      }
      if (event.type === 'turn.ended' && subagents.has(event.agentId)) {
        updateSubagent(event.agentId, {
          endedAt: new Date().toISOString(),
          status: event.reason === 'completed' ? 'completed' : event.reason,
        });
      }

      if (event.type !== 'turn.ended' || event.agentId !== MAIN_AGENT_ID) return undefined;
      return { reason: event.reason, error: event.error };
    },

    finalText() {
      return currentText;
    },

    subagents() {
      return [...subagents.values()];
    },
  };
}
