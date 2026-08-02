import { emit } from './protocol.mjs';

export async function createKimiAdapter(config) {
  const sdk = await import('/opt/kimi-sdk/dist/index.mjs');
  const telemetry = { track() {}, withContext() { return this; }, setContext() {} };
  const harness = await sdk.createKimiHarness({
    homeDir: '/home/node/.kimi-code',
    configPath: '/home/node/.kimi-code/config.toml',
    autoLoadConfig: true,
    skillDirs: [],
    telemetry,
    identity: { productName: 'kimi-code', version: '0.31.1', platform: 'kimi_code_cli' },
    uiMode: 'print',
  });
  const session = await harness.createSession({
    id: 'benchmark-main',
    workDir: '/workspace/tikv',
    model: config.model,
    thinking: config.thinking,
    permission: 'yolo',
    drainAgentTasksOnStop: true,
  });
  const status = await session.getStatus();
  emit('state', { source: 'kimi', data: { kind: 'configured_status', status, swarmConcurrency: { maxRunningTasks: 4, subagentTimeoutMs: 0 } } });
  if (status.model !== config.model || status.thinkingEffort !== config.thinking) {
    throw new Error(`Kimi did not report exact model/thinking selection: ${JSON.stringify(status)}`);
  }

  async function runPhase(phase, prompt, swarm) {
    let currentText = '';
    const subagents = new Map();
    let ended;
    const endedPromise = new Promise((resolve, reject) => { ended = { resolve, reject }; });
    const unsubscribe = session.onEvent((event) => {
      emit('raw_event', { phase, source: 'kimi', event });
      if (event.type === 'turn.step.started') currentText = '';
      if (event.type === 'assistant.delta') currentText += event.delta;
      if (event.type === 'subagent.spawned') subagents.set(event.subagentId, { id: event.subagentId, name: event.subagentName, spawnedAt: new Date().toISOString(), status: 'spawned' });
      if (event.type === 'subagent.started') subagents.set(event.subagentId, { ...(subagents.get(event.subagentId) ?? { id: event.subagentId }), startedAt: new Date().toISOString(), status: 'started' });
      if (event.type === 'subagent.completed' || event.type === 'subagent.failed' || event.type === 'subagent.suspended') subagents.set(event.subagentId, { ...(subagents.get(event.subagentId) ?? { id: event.subagentId }), endedAt: new Date().toISOString(), status: event.type.slice('subagent.'.length) });
      if (event.type === 'turn.ended') {
        if (event.reason === 'completed') ended.resolve();
        else ended.reject(new Error(`Kimi turn ended ${event.reason}: ${JSON.stringify(event.error ?? {})}`));
      }
    });
    try {
      if (swarm) await session.swarm(prompt);
      else await session.prompt(prompt);
      await endedPromise;
    } finally {
      unsubscribe();
    }
    if (currentText.trim() === '') throw new Error('Kimi completed without a final assistant message');
    emit('final', { phase, text: currentText });
    if (swarm) emit('state', { phase, source: 'kimi', data: { kind: 'swarm_summary', subagentCount: subagents.size, subagents: [...subagents.values()] } });
    emit('usage', { phase, source: 'kimi', data: await session.getUsage() });
  }

  return {
    runMain: (prompt) => runPhase('main', prompt, config.adapter === 'kimi-swarm'),
    runPostflight: (prompt) => runPhase('postflight', prompt, false),
    close: async () => { await session.close(); await harness.close(); },
  };
}
