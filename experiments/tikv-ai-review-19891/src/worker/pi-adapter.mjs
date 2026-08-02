import { assistantText, emit } from './protocol.mjs';
import { compactPiEvent } from './pi-events.mjs';

export async function createPiAdapter(config) {
  const sdk = await import('/opt/agent-runtime/node_modules/@earendil-works/pi-coding-agent/dist/index.js');
  const provider = config.model.slice(0, config.model.indexOf('/'));
  const modelId = config.model.slice(config.model.indexOf('/') + 1);
  const modelRuntime = await sdk.ModelRuntime.create({
    authPath: '/home/node/.pi/agent/auth.json',
    modelsPath: '/home/node/.pi/agent/models.json',
  });
  const model = modelRuntime.getModel(provider, modelId);
  if (!model) throw new Error(`Pi model not found: ${config.model}`);
  const resourceLoader = new sdk.DefaultResourceLoader({
    cwd: '/workspace/tikv',
    agentDir: '/home/node/.pi/agent',
    noExtensions: true,
    noSkills: true,
    noPromptTemplates: true,
    noThemes: true,
    noContextFiles: true,
  });
  await resourceLoader.reload();
  const { session } = await sdk.createAgentSession({
    cwd: '/workspace/tikv',
    agentDir: '/home/node/.pi/agent',
    modelRuntime,
    model,
    thinkingLevel: config.thinking,
    resourceLoader,
    sessionManager: sdk.SessionManager.inMemory('/workspace/tikv'),
  });
  if (session.model?.provider !== provider || session.model?.id !== modelId || session.thinkingLevel !== config.thinking) {
    throw new Error(`Pi did not retain exact model/thinking selection: ${JSON.stringify({ provider: session.model?.provider, model: session.model?.id, thinking: session.thinkingLevel })}`);
  }
  emit('state', { source: 'pi', data: { kind: 'configured_status', provider, model: modelId, thinking: session.thinkingLevel } });

  async function runPhase(phase, prompt) {
    let finalText;
    let finalEmitted = false;
    const unsubscribe = session.subscribe((event) => {
      emit('raw_event', { phase, source: 'pi', event: compactPiEvent(event) });
      if (event.type === 'message_end') {
        const text = assistantText(event.message);
        const hasToolCall = Array.isArray(event.message?.content) && event.message.content.some((block) => block?.type === 'toolCall');
        if (text && !hasToolCall && finalText === undefined) {
          finalText = text;
          finalEmitted = true;
          emit('final', { phase, text });
        }
      }
    });
    try { await session.prompt(prompt); } finally { unsubscribe(); }
    const message = [...session.messages].reverse().find((item) => assistantText(item) !== undefined);
    finalText ??= assistantText(message);
    if (!finalText || message === undefined) throw new Error('Pi completed without a final assistant message');
    if (!finalEmitted) emit('final', { phase, text: finalText });
    emit('usage', { phase, source: 'pi', data: message.usage ?? null });
  }

  return {
    runMain: (prompt) => runPhase('main', prompt),
    runPostflight: (prompt) => runPhase('postflight', prompt),
    close: async () => { session.dispose(); await modelRuntime.dispose?.(); },
  };
}
