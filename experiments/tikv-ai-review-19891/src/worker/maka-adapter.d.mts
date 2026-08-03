interface MakaConfig {
  readonly model: string;
  readonly connectionSlug?: string;
  readonly thinking: string;
}

export function splitMakaModel(model: string): { providerType: string; modelId: string };
export function assertMakaThinking(
  config: MakaConfig,
  variants: (providerType: string, modelId: string) => readonly string[],
): { providerType: string; modelId: string; supported: string[] };
export function filterMakaToolSurface(tools: Array<{ name: string }>): {
  enabled: string[]; removed: string[];
};
export function summarizeMakaUsage(events: readonly Record<string, unknown>[]): Record<string, number> | undefined;
export function createMakaAdapter(config: MakaConfig, overrides?: Record<string, unknown>): Promise<{
  runMain(prompt: string): Promise<void>;
  runPostflight(prompt: string): Promise<void>;
  close(): Promise<void>;
}>;
