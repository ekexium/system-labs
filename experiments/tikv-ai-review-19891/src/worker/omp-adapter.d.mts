export interface OmpSubagentSummary {
  readonly id?: string;
  readonly status?: string;
  readonly agent?: string;
  readonly resolvedModel?: string;
  readonly requests?: number;
  readonly tokens?: number;
  readonly cost?: number;
  readonly toolCount?: number;
}

export declare class OmpFrameDecoder {
  constructor(maxReassembledFrameBytes?: number);
  setMaxReassembledFrameBytes(value: number): void;
  pushLine(line: string): unknown[];
}

export declare class OmpPhaseTracker {
  constructor(phase: 'main' | 'postflight');
  readonly finalText?: string;
  readonly activeChildCount: number;
  observe(event: unknown): void;
  mergeSnapshot(subagents: readonly unknown[]): void;
  canCheckQuiescence(): boolean;
  summary(): { readonly subagentCount: number; readonly subagents: readonly OmpSubagentSummary[] };
}

export declare function ompUsageDelta(after: unknown, before: unknown): Record<string, unknown>;

export declare function createOmpAdapter(
  config: { readonly model: string; readonly thinking: string },
  overrides?: { emit(type: string, fields: Record<string, unknown>): void },
): Promise<{
  runMain(prompt: string): Promise<void>;
  runPostflight(prompt: string): Promise<void>;
  close(): Promise<void>;
}>;
