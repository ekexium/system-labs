export interface KimiEvent {
  readonly type: string;
  readonly agentId?: string;
  readonly delta?: string;
  readonly reason?: string;
  readonly error?: unknown;
  readonly subagentId?: string;
  readonly subagentName?: string;
}

export interface KimiSubagentState {
  readonly id: string;
  readonly name?: string;
  readonly spawnedAt?: string;
  readonly startedAt?: string;
  readonly endedAt?: string;
  readonly status?: string;
}

export interface KimiMainTurnEnd {
  readonly reason?: string;
  readonly error?: unknown;
}

export interface KimiPhaseState {
  accept(event: KimiEvent): KimiMainTurnEnd | undefined;
  finalText(): string;
  subagents(): readonly KimiSubagentState[];
}

export function createKimiPhaseState(): KimiPhaseState;
