import { mkdtemp, mkdir, readFile, rm, writeFile } from 'node:fs/promises';
import { homedir, tmpdir } from 'node:os';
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
import { mergeOfficialGrokHostAuth, selectOfficialGrokAuth } from './auth.js';
import { parseJudgeOutput, renderJudgePrompts } from './benchmark.js';
import { projectPath } from './paths.js';
import { runCommand } from './subprocess.js';

export interface JudgeInvocationResult {
  readonly startedAt: string;
  readonly completedAt: string;
  readonly provider: 'openai-codex' | 'xai-official';
  readonly model: 'gpt-5.6-sol' | 'grok-4.6';
  readonly thinking: 'max' | 'high';
  readonly grokVersion?: string;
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

export function parseGrokJudgeStdout(raw: string): string {
  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch {
    return raw;
  }
  if (typeof parsed !== 'object' || parsed === null || Array.isArray(parsed)) return raw;
  const record = parsed as Record<string, unknown>;
  if (typeof record.structuredOutput === 'object' && record.structuredOutput !== null) {
    return JSON.stringify(record.structuredOutput);
  }
  if (typeof record.text === 'string' && record.text.trim() !== '') return record.text;
  return raw;
}

function resolveHostGrokCommand(): string {
  return process.env.GROK_COMMAND ?? join(homedir(), '.grok/bin/grok');
}

export async function invokeFixedJudge(input: {
  readonly taskPrompt: string;
  readonly finalAnswer: string;
}): Promise<JudgeInvocationResult> {
  return invokeOfficialGrokJudge(input);
}

export async function invokeOfficialGrokJudge(input: {
  readonly taskPrompt: string;
  readonly finalAnswer: string;
}): Promise<JudgeInvocationResult> {
  const startedAt = new Date().toISOString();
  const temporaryRoot = await mkdtemp(join(tmpdir(), 'tikv-19891-judge-'));
  const grokHome = join(temporaryRoot, 'grok');
  const workspace = join(temporaryRoot, 'workspace');
  const userPromptPath = join(temporaryRoot, 'user-prompt.txt');
  const schemaPath = projectPath('judge/output-schema.json');
  const hostAuthPath = join(homedir(), '.grok/auth.json');
  const prompts = await renderJudgePrompts(input);
  const hostAuth = JSON.parse(await readFile(hostAuthPath, 'utf8')) as Record<string, unknown>;
  const selected = selectOfficialGrokAuth(hostAuth);
  const grok = resolveHostGrokCommand();

  try {
    await Promise.all([mkdir(grokHome, { recursive: true, mode: 0o700 }), mkdir(workspace)]);
    await writeFile(
      join(grokHome, 'auth.json'),
      `${JSON.stringify({ [selected.key]: selected.entry }, null, 2)}\n`,
      { mode: 0o600 },
    );
    await writeFile(
      join(grokHome, 'config.toml'),
      '[models]\ndefault = "grok-4.6"\n\n[marketplace]\nofficial_marketplace_auto_installed = false\ndefault_skills_installs_purged = true\n',
      { mode: 0o600 },
    );
    await writeFile(userPromptPath, prompts.user, { mode: 0o600 });

    const schema = await readFile(schemaPath, 'utf8');
    const version = (await runCommand(grok, ['--version'])).stdout.trim();
    const invocation = await runCommand(grok, [
      '--prompt-file', userPromptPath,
      '--system-prompt-override', prompts.system,
      '--model', 'grok-4.6',
      '--reasoning-effort', 'high',
      '--json-schema', schema,
      '--verbatim',
      '--no-subagents',
      '--disable-web-search',
      '--no-plan',
      '--always-approve',
      '--no-auto-update',
      '--tools', '',
      '--output-format', 'json',
    ], {
      cwd: workspace,
      env: {
        ...process.env,
        GROK_HOME: grokHome,
        GROK_DISABLE_AUTOUPDATER: '1',
        GROK_TELEMETRY_ENABLED: '0',
        GROK_TELEMETRY_TRACE_UPLOAD: '0',
        GROK_FEEDBACK_ENABLED: '0',
        GROK_CLAUDE_SKILLS_ENABLED: '0',
        GROK_CURSOR_SKILLS_ENABLED: '0',
      },
    });

    try {
      await mergeOfficialGrokHostAuth(
        hostAuthPath,
        selected,
        JSON.parse(await readFile(join(grokHome, 'auth.json'), 'utf8')) as Record<string, unknown>,
      );
    } catch {
      // Writeback failure must not hide a completed Judge answer.
    }

    const rawOutput = parseGrokJudgeStdout(invocation.stdout);
    const events = [JSON.parse(invocation.stdout) as unknown];
    let output: JudgeOutput | undefined;
    let validationError: string | undefined;
    try {
      output = parseJudgeOutput(rawOutput);
    } catch (error) {
      validationError = error instanceof Error ? error.message : String(error);
    }

    return {
      startedAt,
      completedAt: new Date().toISOString(),
      provider: 'xai-official',
      model: 'grok-4.6',
      thinking: 'high',
      grokVersion: version,
      systemPrompt: prompts.system,
      userPrompt: prompts.user,
      rawOutput,
      ...(output === undefined ? {} : { output }),
      ...(validationError === undefined ? {} : { validationError }),
      events,
    };
  } finally {
    await rm(temporaryRoot, { recursive: true, force: true });
  }
}

export async function invokeOpenAiCodexJudge(input: {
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
