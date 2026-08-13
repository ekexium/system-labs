export interface GrokAdapterConfig {
  readonly connectionSlug: string;
  readonly model: string;
  readonly thinking: string;
}

export function grokSubagentSummary(cwd: string, id: string): Promise<{
  readonly id?: string;
  readonly resolvedModel?: string;
  readonly sessionKind?: string;
  readonly agent?: string;
}>;

export function createGrokAdapter(config: GrokAdapterConfig): {
  runMain(prompt: string): Promise<void>;
  runPostflight(prompt: string): Promise<void>;
  close(): Promise<void>;
};
