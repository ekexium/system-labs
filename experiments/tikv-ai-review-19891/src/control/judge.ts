import { mkdtemp, mkdir, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

import {
  createAgentSession,
  DefaultResourceLoader,
  getAgentDir,
  ModelRuntime,
  SessionManager,
  SettingsManager,
} from '@earendil-works/pi-coding-agent';

import type { JudgeOutput } from '../shared/types.js';
import { parseJudgeOutput, renderJudgePrompts } from './benchmark.js';

export interface JudgeInvocationResult {
  readonly startedAt: string;
  readonly completedAt: string;
  readonly provider: 'openai-codex';
  readonly model: 'gpt-5.6-sol';
  readonly thinking: 'max';
  readonly systemPrompt: string;
  readonly userPrompt: string;
  readonly rawOutput: string;
  readonly output?: JudgeOutput;
  readonly validationError?: string;
  readonly events: readonly unknown[];
}

interface JudgeAgentState {
  readonly tools: readonly unknown[];
  systemPrompt: string;
}

export function validateJudgeAssistantText(
  rawOutput: string | undefined,
  messages: readonly unknown[],
): { readonly rawOutput: string; readonly validationError?: string } {
  if (rawOutput !== undefined && rawOutput.trim().length > 0) return { rawOutput };
  const lastAssistant = [...messages].reverse().map((message) =>
    typeof message === 'object' && message !== null ? message as Record<string, unknown> : undefined,
  ).find((message) => message?.role === 'assistant');
  const stopReason = typeof lastAssistant?.stopReason === 'string' ? lastAssistant.stopReason : '<none>';
  const errorMessage = typeof lastAssistant?.errorMessage === 'string'
    ? lastAssistant.errorMessage.replaceAll(/\s+/g, ' ').slice(0, 500)
    : '<none>';
  return {
    rawOutput: rawOutput ?? '',
    validationError: `Judge returned no assistant text (stopReason=${stopReason}, error=${errorMessage})`,
  };
}

export function installExactJudgeSystemPrompt(
  agent: { readonly state: JudgeAgentState },
  systemPrompt: string,
): void {
  agent.state.systemPrompt = systemPrompt;
  if (agent.state.systemPrompt !== systemPrompt) {
    throw new Error('Judge agent did not retain the exact frozen system prompt');
  }
}

export async function createJudgeResourceLoader(input: {
  readonly cwd: string;
  readonly agentDir: string;
  readonly settingsManager: SettingsManager;
  readonly systemPrompt: string;
}): Promise<DefaultResourceLoader> {
  const resourceLoader = new DefaultResourceLoader({
    cwd: input.cwd,
    agentDir: input.agentDir,
    settingsManager: input.settingsManager,
    noExtensions: true,
    noSkills: true,
    noPromptTemplates: true,
    noThemes: true,
    noContextFiles: true,
    systemPromptOverride: () => input.systemPrompt,
    appendSystemPromptOverride: () => [],
    extensionsOverride: (base) => ({
      ...base,
      extensions: [],
      errors: [],
    }),
  });
  await resourceLoader.reload();
  return resourceLoader;
}

function toJsonSafe(value: unknown): unknown {
  return JSON.parse(
    JSON.stringify(value, (_key, item: unknown) =>
      typeof item === 'bigint' ? item.toString() : item,
    ),
  ) as unknown;
}

export async function invokeFixedJudge(input: {
  readonly taskPrompt: string;
  readonly finalAnswer: string;
}): Promise<JudgeInvocationResult> {
  const startedAt = new Date().toISOString();
  const temporaryRoot = await mkdtemp(join(tmpdir(), 'tikv-19891-judge-'));
  const cwd = join(temporaryRoot, 'workspace');
  const agentDir = join(temporaryRoot, 'agent');
  await Promise.all([mkdir(cwd), mkdir(agentDir)]);

  const prompts = await renderJudgePrompts(input);
  const events: unknown[] = [];
  let session: Awaited<ReturnType<typeof createAgentSession>>['session'] | undefined;

  try {
    // Use the host's existing Pi authentication, but never load host custom
    // models or other configuration into the isolated Judge runtime.
    const modelRuntime = await ModelRuntime.create({
      authPath: join(getAgentDir(), 'auth.json'),
      modelsPath: join(agentDir, 'models.json'),
    });
    const model = modelRuntime.getModel('openai-codex', 'gpt-5.6-sol');
    if (model === undefined) {
      throw new Error('Pinned Judge model openai-codex/gpt-5.6-sol is not registered');
    }

    const settingsManager = SettingsManager.inMemory({
      compaction: { enabled: false },
    });
    const resourceLoader = await createJudgeResourceLoader({
      cwd,
      agentDir,
      settingsManager,
      systemPrompt: prompts.system,
    });

    ({ session } = await createAgentSession({
      cwd,
      agentDir,
      modelRuntime,
      model,
      thinkingLevel: 'max',
      noTools: 'all',
      resourceLoader,
      settingsManager,
      sessionManager: SessionManager.inMemory(cwd),
    }));

    if (session.agent.state.tools.length !== 0) {
      throw new Error(`Judge unexpectedly loaded ${session.agent.state.tools.length} tools`);
    }
    // AgentSession's higher-level prompt path rebuilds even a custom prompt by
    // appending its working-directory line. Judge requires the tracked prompt
    // byte-for-byte, so configure and invoke the public low-level Agent after
    // the isolated no-tool session has established model/auth/runtime state.
    installExactJudgeSystemPrompt(session.agent, prompts.system);
    if (session.agent.state.systemPrompt !== prompts.system) {
      throw new Error('Judge system prompt differs from the frozen tracked prompt');
    }
    if (session.thinkingLevel !== 'max') {
      throw new Error(
        `Judge thinking level resolved to ${session.thinkingLevel}; fallback is not allowed`,
      );
    }
    if (session.model?.provider !== 'openai-codex' || session.model.id !== 'gpt-5.6-sol') {
      throw new Error(
        `Judge model resolved to ${session.model?.provider ?? '<none>'}/${session.model?.id ?? '<none>'}`,
      );
    }

    session.subscribe((event) => {
      events.push(toJsonSafe(event));
    });
    await session.agent.prompt(prompts.user);

    const assistant = validateJudgeAssistantText(
      session.getLastAssistantText(),
      session.agent.state.messages,
    );
    const rawOutput = assistant.rawOutput;

    let output: JudgeOutput | undefined;
    let validationError = assistant.validationError;
    if (validationError === undefined) {
      try {
        output = parseJudgeOutput(rawOutput);
      } catch (error) {
        validationError = error instanceof Error ? error.message : String(error);
      }
    }

    return {
      startedAt,
      completedAt: new Date().toISOString(),
      provider: 'openai-codex',
      model: 'gpt-5.6-sol',
      thinking: 'max',
      systemPrompt: prompts.system,
      userPrompt: prompts.user,
      rawOutput,
      ...(output === undefined ? {} : { output }),
      ...(validationError === undefined ? {} : { validationError }),
      events,
    };
  } finally {
    session?.dispose();
    await rm(temporaryRoot, { recursive: true, force: true });
  }
}
