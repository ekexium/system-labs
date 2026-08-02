export const CONFORMANCE_MAIN_PROMPT = `Use an available local file or shell tool to inspect the current Git commit.

After the tool completes, your entire final response must be exactly this single line, with no explanation, result summary, punctuation, code fence, or other text:
CONFORMANCE_MAIN_OK`;

export const CONFORMANCE_POSTFLIGHT_PROMPT = `Do not use tools. Your entire final response must be exactly this single line, with no explanation, punctuation, code fence, or other text:
CONFORMANCE_POSTFLIGHT_OK`;

export const CONFORMANCE_SWARM_PROMPT = `Use Swarm delegation for this task. You must start two read-only subagents in parallel: one must inspect the current Git commit hash, and the other must inspect the current Git commit subject. Wait for both delegated results; do not perform both inspections only in the main agent.

After both subagents complete, your entire final response must be exactly this single line, with no explanation, result summary, punctuation, code fence, or other text:
CONFORMANCE_MAIN_OK`;

export function isExactConformanceAnswer(answer: string, expected: string): boolean {
  return answer.trim() === expected;
}

export interface ConformanceEvent {
  readonly type?: string;
  readonly data?: {
    readonly kind?: string;
    readonly subagentCount?: number;
    readonly subagentId?: string;
    readonly subagents?: readonly { readonly id?: string; readonly status?: string }[];
  } | undefined;
}

export function hasKimiSwarmEvidence(events: readonly ConformanceEvent[]): boolean {
  const summary = events.find((event) => event.type === 'state' && event.data?.kind === 'swarm_summary');
  const subagents = summary?.data?.subagents ?? [];
  const ids = subagents.flatMap((subagent) => subagent.id === undefined ? [] : [subagent.id]);
  if ((summary?.data?.subagentCount ?? 0) < 2 || new Set(ids).size < 2) return false;
  if (subagents.some((subagent) => subagent.status !== 'completed')) return false;

  const lifecycleIds = (type: string): Set<string> => new Set(events.flatMap((event) => (
    event.type === type && event.data?.subagentId !== undefined ? [event.data.subagentId] : []
  )));
  const spawned = lifecycleIds('subagent.spawned');
  const completed = lifecycleIds('subagent.completed');
  return ids.every((id) => spawned.has(id) && completed.has(id));
}
