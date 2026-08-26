import { createHash } from 'node:crypto';
import { readFile } from 'node:fs/promises';

import type {
  AgentDefinition,
  AgentId,
  CaseId,
  JudgeOutput,
  PromptDefinition,
  PromptId,
  ThinkingLevel,
  TrialSelection,
} from '../shared/types.js';
import { projectPath } from './paths.js';

export const AGENTS: Readonly<Record<AgentId, AgentDefinition>> = {
  'codex-gpt-5.6-sol': {
    id: 'codex-gpt-5.6-sol',
    adapter: 'codex',
    model: 'gpt-5.6-sol',
    supportedThinking: ['high', 'max', 'ultra'],
  },
  'pi-gpt-5.6-sol': {
    id: 'pi-gpt-5.6-sol',
    adapter: 'pi',
    model: 'openai-codex/gpt-5.6-sol',
    supportedThinking: ['high', 'max'],
  },
  'pi-deepseek-v4-flash': {
    id: 'pi-deepseek-v4-flash',
    adapter: 'pi',
    model: 'deepseek/deepseek-v4-flash',
    supportedThinking: ['high', 'max'],
  },
  'pi-openrouter-ox-alpha': {
    id: 'pi-openrouter-ox-alpha',
    adapter: 'pi',
    model: 'openrouter/stealth/ox-alpha',
    supportedThinking: ['high'],
  },
  'kimi-code-normal-k3': {
    id: 'kimi-code-normal-k3',
    adapter: 'kimi-normal',
    model: 'kimi-code/k3',
    supportedThinking: ['high', 'max'],
  },
  'kimi-code-swarm-k3': {
    id: 'kimi-code-swarm-k3',
    adapter: 'kimi-swarm',
    model: 'kimi-code/k3',
    supportedThinking: ['high', 'max'],
  },
  'maka-gpt-5.6-sol': {
    id: 'maka-gpt-5.6-sol',
    adapter: 'maka',
    model: 'openai-codex/gpt-5.6-sol',
    connectionSlug: 'codex-subscription',
    supportedThinking: ['high'],
  },
  'maka-deepseek-v4-flash': {
    id: 'maka-deepseek-v4-flash',
    adapter: 'maka',
    model: 'deepseek/deepseek-v4-flash',
    connectionSlug: 'deepseek',
    supportedThinking: ['high', 'max'],
  },
  'maka-kimi-k3': {
    id: 'maka-kimi-k3',
    adapter: 'maka',
    model: 'kimi-coding-plan/k3',
    connectionSlug: 'kimi-coding-plan',
    supportedThinking: ['max'],
  },
  'prime-gpt-5.6-sol': {
    id: 'prime-gpt-5.6-sol',
    adapter: 'prime',
    model: 'openai-codex/gpt-5.6-sol',
    supportedThinking: ['high'],
  },
  'omp-gpt-5.6-sol': {
    id: 'omp-gpt-5.6-sol',
    adapter: 'omp',
    model: 'openai-codex/gpt-5.6-sol',
    supportedThinking: ['high'],
  },
  'grok-build-grok-4.6': {
    id: 'grok-build-grok-4.6',
    adapter: 'grok',
    model: 'grok-4.6',
    connectionSlug: 'official',
    supportedThinking: ['high'],
  },
};

export const PROMPTS: Readonly<Record<PromptId, PromptDefinition>> = {
  'commit-review-v1': {
    id: 'commit-review-v1',
    caseId: 'commit-review',
    file: 'prompts/commit-review.txt',
  },
  'commit-review-budget-v1': {
    id: 'commit-review-budget-v1',
    caseId: 'commit-review',
    file: 'prompts/commit-review-budget.txt',
  },
  'commit-review-thermo-v1': {
    id: 'commit-review-thermo-v1',
    caseId: 'commit-review',
    file: 'prompts/commit-review.txt',
    skillFile: 'skills/thermo-nuclear-code-quality-review/SKILL.md',
  },
  'range-blind-v1': {
    id: 'range-blind-v1',
    caseId: 'range-review',
    file: 'prompts/range-blind.txt',
  },
  'range-symptom-v1': {
    id: 'range-symptom-v1',
    caseId: 'range-review',
    file: 'prompts/range-symptom.txt',
  },
  'range-stale-snapshot-v1': {
    id: 'range-stale-snapshot-v1',
    caseId: 'range-review',
    file: 'prompts/range-stale-snapshot.txt',
  },
  'range-stale-snapshot-budget-v1': {
    id: 'range-stale-snapshot-budget-v1',
    caseId: 'range-review',
    file: 'prompts/range-stale-snapshot-budget.txt',
  },
  'range-stale-snapshot-thermo-v1': {
    id: 'range-stale-snapshot-thermo-v1',
    caseId: 'range-review',
    file: 'prompts/range-stale-snapshot.txt',
    skillFile: 'skills/thermo-nuclear-code-quality-review/SKILL.md',
  },
};

export const THERMO_SKILL_CUE = 'Use the thermo-nuclear-code-quality-review skill.';
export const THERMO_SKILL_ID = 'thermo-nuclear-code-quality-review';
export const THERMO_SKILL_SOURCE_COMMIT = '6e3d2ea56d7d446b955eaae6ac4c8eef8bf504cf';
export const THERMO_SKILL_SHA256 = '7faca08b51b643b2ddd0836f92af15574444024685dcc1e677dbbb39ae8c9e8f';

export const CASE_IDS = ['commit-review', 'range-review'] as const;
export const PROMPT_IDS = Object.keys(PROMPTS) as PromptId[];
export const AGENT_IDS = Object.keys(AGENTS) as AgentId[];
export const THINKING_LEVELS = ['high', 'max', 'ultra'] as const;

function sha256(text: string): string {
  return createHash('sha256').update(text, 'utf8').digest('hex');
}

async function readTrackedText(relativePath: string): Promise<string> {
  return readFile(projectPath(relativePath), 'utf8');
}

export async function loadPrompt(promptId: PromptId): Promise<string> {
  const definition = PROMPTS[promptId];
  const prompt = await readTrackedText(definition.file);
  if (definition.skillFile === undefined) return prompt;
  const skill = await readTrackedText(definition.skillFile);
  if (sha256(skill) !== THERMO_SKILL_SHA256) {
    throw new Error(`Pinned skill ${definition.skillFile} hash mismatch`);
  }
  return `${prompt}\n${THERMO_SKILL_CUE}\n\n${skill}`;
}

export async function loadPostflightPrompt(): Promise<string> {
  return readTrackedText('prompts/postflight.txt');
}

export async function resolveTrialSelection(input: {
  readonly caseId: CaseId;
  readonly promptId: PromptId;
  readonly agentId: AgentId;
  readonly thinking: ThinkingLevel;
}): Promise<TrialSelection> {
  const promptDefinition = PROMPTS[input.promptId];
  if (promptDefinition.caseId !== input.caseId) {
    throw new Error(
      `Prompt ${input.promptId} belongs to ${promptDefinition.caseId}, not ${input.caseId}`,
    );
  }

  const agent = AGENTS[input.agentId];
  if (!agent.supportedThinking.includes(input.thinking)) {
    throw new Error(
      `Agent ${input.agentId} does not support thinking=${input.thinking}; no fallback is allowed`,
    );
  }

  const prompt = await loadPrompt(input.promptId);
  return {
    ...input,
    prompt,
    promptSha256: sha256(prompt),
    agent,
    imageTarget: input.caseId,
  };
}

export async function renderJudgePrompts(input: {
  readonly taskPrompt: string;
  readonly finalAnswer: string;
}): Promise<{ readonly system: string; readonly user: string }> {
  const [system, template] = await Promise.all([
    readTrackedText('judge/system.txt'),
    readTrackedText('judge/user-template-v3.txt'),
  ]);

  const taskMarker = '{{TASK_PROMPT_JSON}}';
  const answerMarker = '{{CANDIDATE_FINAL_ANSWER_JSON}}';
  if (template.split(taskMarker).length !== 2 || template.split(answerMarker).length !== 2) {
    throw new Error('Judge template must contain each substitution marker exactly once');
  }

  const substitutions: Readonly<Record<string, string>> = {
    [taskMarker]: JSON.stringify(input.taskPrompt),
    [answerMarker]: JSON.stringify(input.finalAnswer),
  };

  return {
    system,
    // A single callback replacement scans only the original template. It does
    // not interpret marker-like text embedded in untrusted substituted data.
    user: template.replace(
      /\{\{TASK_PROMPT_JSON\}\}|\{\{CANDIDATE_FINAL_ANSWER_JSON\}\}/g,
      (marker) => substitutions[marker] ?? marker,
    ),
  };
}

export function parseJudgeOutput(raw: string): JudgeOutput {
  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch (error) {
    throw new Error(`Judge output is not valid JSON: ${String(error)}`);
  }

  if (typeof parsed !== 'object' || parsed === null || Array.isArray(parsed)) {
    throw new Error('Judge output must be a JSON object');
  }

  const keys = Object.keys(parsed).sort();
  if (keys.length !== 2 || keys[0] !== 'explanation' || keys[1] !== 'score') {
    throw new Error('Judge output must contain exactly score and explanation');
  }

  const record = parsed as Record<string, unknown>;
  if (!Number.isInteger(record.score) || (record.score as number) < 0 || (record.score as number) > 4) {
    throw new Error('Judge score must be an integer from 0 through 4');
  }
  if (typeof record.explanation !== 'string' || record.explanation.trim().length === 0) {
    throw new Error('Judge explanation must be a non-empty string');
  }

  return {
    score: record.score as number,
    explanation: record.explanation,
  };
}

export function isCaseId(value: string): value is CaseId {
  return (CASE_IDS as readonly string[]).includes(value);
}

export function isPromptId(value: string): value is PromptId {
  return (PROMPT_IDS as readonly string[]).includes(value);
}

export function isAgentId(value: string): value is AgentId {
  return (AGENT_IDS as readonly string[]).includes(value);
}

export function isThinkingLevel(value: string): value is ThinkingLevel {
  return (THINKING_LEVELS as readonly string[]).includes(value);
}
