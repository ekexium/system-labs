export const CONFORMANCE_MAIN_PROMPT = `Use an available local file or shell tool to inspect the current Git commit.

After the tool completes, your entire final response must be exactly this single line, with no explanation, result summary, punctuation, code fence, or other text:
CONFORMANCE_MAIN_OK`;

export const CONFORMANCE_POSTFLIGHT_PROMPT = `Do not use tools. Your entire final response must be exactly this single line, with no explanation, punctuation, code fence, or other text:
CONFORMANCE_POSTFLIGHT_OK`;

export const CONFORMANCE_SWARM_PROMPT = `Use Swarm delegation for this task. You must start two read-only subagents in parallel: one must inspect the current Git commit hash, and the other must inspect the current Git commit subject. Wait for both delegated results; do not perform both inspections only in the main agent.

After both subagents complete, your entire final response must be exactly this single line, with no explanation, result summary, punctuation, code fence, or other text:
CONFORMANCE_MAIN_OK`;

export const CONFORMANCE_PRIME_RLM_PROMPT = `Use Prime Agent's native RLM delegation for this task. Start exactly two read-only child agents in parallel: one must inspect the current Git commit hash, and the other must inspect the current Git commit subject. Tell both children to send their findings back to the parent with the native agent messaging capability. Wait for both replies and synthesize only after both children are terminal; do not perform both inspections only in the parent.

After both child agents complete, your entire final response must be exactly this single line, with no explanation, result summary, punctuation, code fence, or other text:
CONFORMANCE_MAIN_OK`;

export const CONFORMANCE_OMP_TASK_PROMPT = `Use OMP's native task tool for this task. In one batch task call, start exactly two read-only subagents in parallel: one must inspect the current Git commit hash, and the other must inspect the current Git commit subject. Wait for both delegated results; do not perform either inspection in the main agent.

After both subagents complete, your entire final response must be exactly this single line, with no explanation, result summary, punctuation, code fence, or other text:
CONFORMANCE_MAIN_OK`;

export const CONFORMANCE_GROK_SUBAGENT_PROMPT = `Use Grok Build's native subagents for this task. Start exactly two read-only explore subagents in parallel: one must inspect the first non-empty line of Cargo.toml, and the other must inspect the first non-empty line of README.md. Wait for both delegated results; do not perform either inspection in the main agent.

After both subagents complete, your entire final response must be exactly this single line, with no explanation, result summary, punctuation, code fence, or other text:
CONFORMANCE_MAIN_OK`;

export function isExactConformanceAnswer(answer: string, expected: string): boolean {
  return answer.trim() === expected;
}

export interface ConformanceEvent {
  readonly phase?: 'main' | 'postflight';
  readonly type?: string;
  readonly data?: {
    readonly kind?: string;
    readonly subagentCount?: number;
    readonly subagentId?: string;
    readonly id?: string;
    readonly subagents?: readonly { readonly id?: string; readonly status?: string; readonly repliedSinceTask?: boolean; readonly resolvedModel?: string }[];
    readonly connectionSlug?: string;
    readonly providerType?: string;
    readonly provider?: string;
    readonly model?: string;
    readonly modelId?: string;
    readonly thinking?: string;
    readonly mode?: string;
    readonly sessionId?: string;
    readonly status?: string;
    readonly toolSurface?: {
      readonly enabled?: readonly string[];
      readonly removed?: readonly string[];
    };
    readonly skillSurface?: { readonly enabled?: readonly string[] };
  } | undefined;
}

export function hasOmpConformanceEvidence(
  events: readonly ConformanceEvent[],
  expected: { readonly model: string; readonly thinking: string },
): boolean {
  const separator = expected.model.indexOf('/');
  const provider = expected.model.slice(0, separator);
  const model = expected.model.slice(separator + 1);
  const configured = events.filter((event) => event.type === 'state' && event.data?.kind === 'configured');
  if (configured.length !== 2 || configured.some((event) => {
    const enabled = event.data?.toolSurface?.enabled ?? [];
    const forbidden = new Set(['ask', 'browser', 'computer', 'github', 'manage_skill', 'memory_edit', 'recall', 'reflect', 'retain', 'web_search']);
    return event.data?.provider !== provider || event.data?.model !== model ||
      event.data?.thinking !== expected.thinking || event.data?.mode !== 'default-task-capable' ||
      !['read', 'bash', 'edit', 'write', 'glob', 'grep', 'task', 'todo'].every((name) => enabled.includes(name)) ||
      enabled.some((name) => forbidden.has(name) || name.startsWith('mcp__'));
  })) return false;
  const sessionIds = new Set(configured.flatMap((event) => event.data?.sessionId ? [event.data.sessionId] : []));
  if (sessionIds.size !== 1) return false;

  const summary = events.find((event) => event.type === 'state' && event.data?.kind === 'task_summary' && event.phase === 'main');
  const subagents = summary?.data?.subagents ?? [];
  const ids = subagents.flatMap((subagent) => subagent.id === undefined ? [] : [subagent.id]);
  if ((summary?.data?.subagentCount ?? 0) !== 2 || new Set(ids).size !== 2 ||
      subagents.some((subagent) => subagent.status !== 'completed' || subagent.resolvedModel !== expected.model)) return false;
  const lifecycleIds = (type: string): Set<string> => new Set(events.flatMap((event) =>
    event.type === type && event.data?.id !== undefined ? [event.data.id] : []));
  const started = lifecycleIds('subagent.started');
  const completed = lifecycleIds('subagent.completed');
  return ids.every((id) => started.has(id) && completed.has(id));
}

export function hasGrokConformanceEvidence(
  events: readonly ConformanceEvent[],
  expected: { readonly model: string; readonly thinking: string },
): boolean {
  const required = [
    'get_command_or_subagent_output', 'grep', 'kill_command_or_subagent', 'list_dir',
    'read_file', 'run_terminal_command', 'search_replace', 'spawn_subagent', 'todo_write', 'write',
  ];
  const forbidden = new Set([
    'ask_user_question', 'enter_plan_mode', 'exit_plan_mode', 'image_edit', 'image_gen',
    'image_to_video', 'monitor', 'reference_to_video', 'scheduler_create', 'scheduler_delete',
    'scheduler_list', 'search_tool', 'use_tool', 'workflow',
  ]);
  const configured = events.filter((event) => event.type === 'state' && event.data?.kind === 'configured');
  if (configured.length !== 2 || configured.some((event) => {
    const enabled = event.data?.toolSurface?.enabled ?? [];
    return event.data?.connectionSlug !== 'packycode' || event.data?.model !== expected.model ||
      event.data?.thinking !== expected.thinking || event.data?.mode !== 'default-subagents' ||
      required.some((name) => !enabled.includes(name)) || enabled.some((name) => forbidden.has(name));
  })) return false;
  const sessionIds = new Set(configured.flatMap((event) => event.data?.sessionId ? [event.data.sessionId] : []));
  if (sessionIds.size !== 1) return false;

  const summary = events.find((event) => event.phase === 'main' && event.type === 'state' && event.data?.kind === 'subagent_summary');
  const children = summary?.data?.subagents ?? [];
  const ids = children.flatMap((child) => child.id === undefined ? [] : [child.id]);
  if ((summary?.data?.subagentCount ?? 0) !== 2 || new Set(ids).size !== 2 ||
      children.some((child) => child.status !== 'completed' || child.resolvedModel !== expected.model)) return false;
  const lifecycleIds = (type: string): Set<string> => new Set(events.flatMap((event) =>
    event.phase === 'main' && event.type === type && event.data?.id !== undefined ? [event.data.id] : []));
  const started = lifecycleIds('subagent.started');
  const completed = lifecycleIds('subagent.completed');
  return ids.every((id) => started.has(id) && completed.has(id));
}

export function hasPrimeConformanceEvidence(
  events: readonly ConformanceEvent[],
  expected: { readonly model: string; readonly thinking: string },
): boolean {
  const separator = expected.model.indexOf('/');
  const provider = expected.model.slice(0, separator);
  const model = expected.model.slice(separator + 1);
  const configured = events.filter((event) => event.type === 'state' && event.data?.kind === 'configured');
  if (configured.length !== 2 || configured.some((event) =>
    event.data?.provider !== provider ||
    event.data?.model !== model ||
    event.data?.thinking !== expected.thinking ||
    event.data?.mode !== 'rlm' ||
    event.data?.toolSurface?.enabled?.length !== 1 ||
    event.data.toolSurface.enabled[0] !== 'ipython' ||
    event.data?.skillSurface?.enabled?.join(',') !== 'agent-message,agent-observe,attach-image,compact,edit,goal,refine,rlm-heartbeat,skill-creator'
  )) return false;
  const sessionIds = new Set(configured.flatMap((event) => event.data?.sessionId ? [event.data.sessionId] : []));
  if (sessionIds.size !== 1) return false;
  const summary = events.find((event) => event.type === 'state' && event.data?.kind === 'rlm_summary' && event.phase === 'main');
  const subagents = summary?.data?.subagents ?? [];
  const ids = subagents.flatMap((subagent) => subagent.id === undefined ? [] : [subagent.id]);
  return (summary?.data?.subagentCount ?? 0) === 2 && new Set(ids).size === 2 &&
    subagents.every((subagent) => subagent.status === 'done' && subagent.repliedSinceTask === true);
}

export function hasMakaConformanceEvidence(
  events: readonly ConformanceEvent[],
  expected: { readonly connectionSlug: string; readonly model: string; readonly thinking: string },
): boolean {
  const separator = expected.model.indexOf('/');
  const providerType = expected.model.slice(0, separator);
  const modelId = expected.model.slice(separator + 1);
  const configured = events.filter((event) => event.type === 'state' && event.data?.kind === 'configured');
  if (configured.length !== 2 || configured.some((event) =>
    event.data?.connectionSlug !== expected.connectionSlug ||
    event.data?.providerType !== providerType ||
    event.data?.modelId !== modelId ||
    event.data?.thinking !== expected.thinking ||
    event.data?.mode !== 'normal'
  )) return false;
  const invocations = events.filter((event) => event.type === 'state' && event.data?.kind === 'invocation_result');
  if (invocations.length !== 2 || invocations.some((event) => event.data?.status !== 'completed')) return false;
  const sessionIds = new Set(invocations.flatMap((event) => event.data?.sessionId ? [event.data.sessionId] : []));
  if (sessionIds.size !== 1) return false;
  const forbidden = new Set(['Automation', 'FetchURL', 'Skill', 'SkillSearch', 'WebSearch']);
  return invocations.every((event) => {
    const enabled = event.data?.toolSurface?.enabled ?? [];
    return ['Bash', 'Read', 'Write', 'Edit', 'Glob', 'Grep'].every((name) => enabled.includes(name)) &&
      enabled.every((name) => !forbidden.has(name) && !name.startsWith('mcp__'));
  });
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
