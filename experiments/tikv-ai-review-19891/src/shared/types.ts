export type CaseId = 'commit-review' | 'range-review';

export type PromptId =
  | 'commit-review-v1'
  | 'commit-review-budget-v1'
  | 'commit-review-thermo-v1'
  | 'range-blind-v1'
  | 'range-symptom-v1'
  | 'range-stale-snapshot-v1'
  | 'range-stale-snapshot-budget-v1'
  | 'range-stale-snapshot-thermo-v1';

export type AgentId =
  | 'codex-gpt-5.6-sol'
  | 'pi-gpt-5.6-sol'
  | 'pi-deepseek-v4-flash'
  | 'pi-openrouter-ox-alpha'
  | 'kimi-code-normal-k3'
  | 'kimi-code-swarm-k3'
  | 'maka-gpt-5.6-sol'
  | 'maka-deepseek-v4-flash'
  | 'maka-kimi-k3'
  | 'prime-gpt-5.6-sol'
  | 'omp-gpt-5.6-sol'
  | 'grok-build-grok-4.6';

export type ThinkingLevel = 'high' | 'max' | 'ultra';

export type AdapterKind = 'codex' | 'pi' | 'kimi-normal' | 'kimi-swarm' | 'maka' | 'prime' | 'omp' | 'grok' | 'mock';

export interface AgentDefinition {
  readonly id: AgentId | 'mock-agent';
  readonly adapter: AdapterKind;
  readonly model: string;
  readonly connectionSlug?: string;
  readonly supportedThinking: readonly ThinkingLevel[];
}

export interface PromptDefinition {
  readonly id: PromptId;
  readonly caseId: CaseId;
  readonly file: string;
  readonly skillFile?: string;
}

export interface TrialSelection {
  readonly caseId: CaseId;
  readonly promptId: PromptId;
  readonly agentId: AgentId;
  readonly thinking: ThinkingLevel;
  readonly prompt: string;
  readonly promptSha256: string;
  readonly agent: AgentDefinition;
  readonly imageTarget: CaseId;
}

export interface JudgeOutput {
  readonly score: number;
  readonly explanation: string;
}
