export type TrialPhase = 'main' | 'postflight';

export interface WorkerEnvelope {
  readonly protocolVersion: 1;
  readonly timestamp: string;
  readonly type: 'ready' | 'raw_event' | 'final' | 'usage' | 'done' | 'error' | 'state';
  readonly phase?: TrialPhase;
  readonly source?: string;
  readonly event?: unknown;
  readonly text?: string;
  readonly data?: unknown;
  readonly message?: string;
}

export interface NormalizedEvent {
  readonly timestamp: string;
  readonly phase: TrialPhase;
  readonly type: string;
  readonly source: string;
  readonly toolCallId?: string | undefined;
  readonly toolName?: string | undefined;
  readonly isError?: boolean | undefined;
  readonly data?: unknown;
}

function record(value: unknown): Record<string, unknown> | undefined {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : undefined;
}

function stringField(value: unknown): string | undefined {
  return typeof value === 'string' ? value : undefined;
}

export function parseWorkerEnvelope(line: string): WorkerEnvelope {
  const value = JSON.parse(line) as unknown;
  const item = record(value);
  if (item === undefined || item.protocolVersion !== 1 || typeof item.type !== 'string') {
    throw new Error('Invalid benchmark worker envelope');
  }
  const allowed = new Set(['ready', 'raw_event', 'final', 'usage', 'done', 'error', 'state']);
  if (!allowed.has(item.type)) throw new Error(`Unknown benchmark worker event: ${item.type}`);
  return value as WorkerEnvelope;
}

export function normalizeRawEvent(envelope: WorkerEnvelope): NormalizedEvent[] {
  if (envelope.type !== 'raw_event' || envelope.phase === undefined || envelope.source === undefined) {
    return [];
  }
  const event = record(envelope.event);
  if (event === undefined) return [];
  const common = {
    timestamp: envelope.timestamp,
    phase: envelope.phase,
    source: envelope.source,
  } as const;

  if (envelope.source === 'pi') {
    const type = stringField(event.type);
    if (type === 'tool_execution_start') {
      return [{ ...common, type: 'tool_start', toolCallId: stringField(event.toolCallId), toolName: stringField(event.toolName), data: event.args }];
    }
    if (type === 'tool_execution_end') {
      return [{ ...common, type: 'tool_end', toolCallId: stringField(event.toolCallId), toolName: stringField(event.toolName), isError: event.isError === true, data: event.result }];
    }
    if (type === 'message_end') return [{ ...common, type: 'message_end', data: event.message }];
    if (type === 'agent_settled') return [{ ...common, type: 'agent_settled' }];
    return [{ ...common, type: `pi.${type ?? 'unknown'}`, data: event }];
  }

  if (envelope.source === 'codex') {
    const type = stringField(event.type) ?? 'unknown';
    const item = record(event.item);
    if (type === 'item.started' && item !== undefined && item.type === 'command_execution') {
      return [{ ...common, type: 'tool_start', toolCallId: stringField(item.id), toolName: 'shell', data: item }];
    }
    if (type === 'item.completed' && item !== undefined && item.type === 'command_execution') {
      return [{ ...common, type: 'tool_end', toolCallId: stringField(item.id), toolName: 'shell', isError: item.status !== 'completed', data: item }];
    }
    return [{ ...common, type: `codex.${type}`, data: event }];
  }

  if (envelope.source === 'kimi') {
    const type = stringField(event.type) ?? 'unknown';
    if (type === 'tool.call.started') {
      return [{ ...common, type: 'tool_start', toolCallId: stringField(event.toolCallId) ?? stringField(event.id), toolName: stringField(event.toolName) ?? stringField(event.name), data: event }];
    }
    if (type === 'tool.result') {
      return [{ ...common, type: 'tool_end', toolCallId: stringField(event.toolCallId) ?? stringField(event.id), toolName: stringField(event.toolName) ?? stringField(event.name), isError: event.isError === true, data: event }];
    }
    if (type.startsWith('subagent.')) return [{ ...common, type, data: event }];
    return [{ ...common, type: `kimi.${type}`, data: event }];
  }

  if (envelope.source === 'maka') {
    const type = stringField(event.type) ?? 'unknown';
    if (type === 'tool_start') {
      return [{ ...common, type: 'tool_start', toolCallId: stringField(event.toolUseId), toolName: stringField(event.toolName), data: event.args }];
    }
    if (type === 'tool_result') {
      return [{ ...common, type: 'tool_end', toolCallId: stringField(event.toolUseId), isError: event.isError === true, data: event.content }];
    }
    return [{ ...common, type: `maka.${type}`, data: event }];
  }

  if (envelope.source === 'prime') {
    const type = stringField(event.type) ?? 'unknown';
    if (type === 'tool_execution_start') {
      return [{ ...common, type: 'tool_start', toolCallId: stringField(event.toolCallId), toolName: stringField(event.toolName), data: event.args }];
    }
    if (type === 'tool_execution_end') {
      return [{ ...common, type: 'tool_end', toolCallId: stringField(event.toolCallId), toolName: stringField(event.toolName), isError: event.isError === true, data: event.result }];
    }
    if (type === 'rlm_child_update') return [{ ...common, type: 'prime.rlm_child_update', data: event.child }];
    if (type === 'message_end') return [{ ...common, type: 'message_end', data: event.message }];
    return [{ ...common, type: `prime.${type}`, data: event }];
  }

  if (envelope.source === 'omp') {
    const type = stringField(event.type) ?? 'unknown';
    if (type === 'tool_execution_start') {
      return [{ ...common, type: 'tool_start', toolCallId: stringField(event.toolCallId), toolName: stringField(event.toolName), data: event.args }];
    }
    if (type === 'tool_execution_end') {
      return [{ ...common, type: 'tool_end', toolCallId: stringField(event.toolCallId), toolName: stringField(event.toolName), isError: event.isError === true, data: event.result }];
    }
    if (type === 'subagent_lifecycle') {
      const payload = record(event.payload);
      const status = stringField(payload?.status) ?? 'unknown';
      return [{ ...common, type: `subagent.${status}`, data: payload }];
    }
    if (type === 'subagent_progress') return [{ ...common, type: 'omp.subagent_progress', data: event.payload }];
    if (type === 'subagent_event') return [{ ...common, type: 'omp.subagent_event', data: event.payload }];
    if (type === 'message_end') return [{ ...common, type: 'message_end', data: event.message }];
    return [{ ...common, type: `omp.${type}`, data: event }];
  }

  if (envelope.source === 'grok') {
    const type = stringField(event.type) ?? 'unknown';
    if (type === 'subagent_lifecycle') {
      const status = stringField(event.status) ?? 'unknown';
      return [{ ...common, type: `subagent.${status}`, data: event }];
    }
    const message = record(event.message);
    const content = Array.isArray(message?.content) ? message.content : [];
    const normalized: NormalizedEvent[] = [];
    for (const item of content) {
      const block = record(item);
      if (block?.type === 'tool_use') {
        normalized.push({ ...common, type: 'tool_start', toolCallId: stringField(block.id), toolName: stringField(block.name), data: block.input });
      }
      if (block?.type === 'tool_result') {
        normalized.push({ ...common, type: 'tool_end', toolCallId: stringField(block.tool_use_id), isError: block.is_error === true, data: block.content });
      }
    }
    if (normalized.length > 0) return normalized;
    return [{ ...common, type: `grok.${type}`, data: event }];
  }

  if (envelope.source === 'mock') {
    return [{ ...common, type: stringField(event.type) ?? 'mock.unknown', data: event }];
  }

  return [{ ...common, type: `${envelope.source}.unknown`, data: event }];
}
