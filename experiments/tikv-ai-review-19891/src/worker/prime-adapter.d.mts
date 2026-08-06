export interface PrimeChildSummary {
  readonly id: string;
  readonly status: string;
  readonly sessionName?: string;
  readonly repliedSinceTask?: boolean;
}

export declare class PrimePhaseTracker {
  constructor(phase: 'main' | 'postflight');
  readonly phase: 'main' | 'postflight';
  readonly finalText: string | undefined;
  readonly activeChildCount: number;
  observe(event: unknown): void;
  canCheckQuiescence(): boolean;
  summary(): { readonly subagentCount: number; readonly subagents: readonly PrimeChildSummary[] };
}

export declare function primeUsageDelta(after: unknown, before: unknown): unknown;
export declare function createPrimeAdapter(config: {
  readonly model: string;
  readonly thinking: string;
}, overrides?: { readonly emit?: (type: string, fields?: Record<string, unknown>) => void }): Promise<{
  runMain(prompt: string): Promise<void>;
  runPostflight(prompt: string): Promise<void>;
  close(): Promise<void>;
}>;
