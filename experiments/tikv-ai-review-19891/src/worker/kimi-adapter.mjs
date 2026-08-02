import { emit } from './protocol.mjs';
import { createKimiPhaseState } from './kimi-phase.mjs';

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
    const phaseState = createKimiPhaseState();
    let ended;
    const endedPromise = new Promise((resolve, reject) => { ended = { resolve, reject }; });
    const unsubscribe = session.onEvent((event) => {
      emit('raw_event', { phase, source: 'kimi', event });
      const mainTurnEnd = phaseState.accept(event);
      if (mainTurnEnd !== undefined) {
        if (mainTurnEnd.reason === 'completed') ended.resolve();
        else ended.reject(new Error(`Kimi turn ended ${mainTurnEnd.reason}: ${JSON.stringify(mainTurnEnd.error ?? {})}`));
      }
    });
    try {
      if (swarm) await session.swarm(prompt);
      else await session.prompt(prompt);
      await endedPromise;
    } finally {
      unsubscribe();
    }
    const finalText = phaseState.finalText();
    if (finalText.trim() === '') throw new Error('Kimi completed without a final assistant message');
    emit('final', { phase, text: finalText });
    const subagents = phaseState.subagents();
    if (swarm) emit('state', { phase, source: 'kimi', data: { kind: 'swarm_summary', subagentCount: subagents.length, subagents } });
    emit('usage', { phase, source: 'kimi', data: await session.getUsage() });
  }

  return {
    runMain: (prompt) => runPhase('main', prompt, config.adapter === 'kimi-swarm'),
    runPostflight: (prompt) => runPhase('postflight', prompt, false),
    close: async () => { await session.close(); await harness.close(); },
  };
}
