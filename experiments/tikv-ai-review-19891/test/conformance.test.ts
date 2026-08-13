import assert from 'node:assert/strict';
import test from 'node:test';

import {
  CONFORMANCE_MAIN_PROMPT,
  CONFORMANCE_GROK_SUBAGENT_PROMPT,
  CONFORMANCE_OMP_TASK_PROMPT,
  CONFORMANCE_POSTFLIGHT_PROMPT,
  CONFORMANCE_PRIME_RLM_PROMPT,
  CONFORMANCE_SWARM_PROMPT,
  hasKimiSwarmEvidence,
  hasGrokConformanceEvidence,
  hasMakaConformanceEvidence,
  hasOmpConformanceEvidence,
  hasPrimeConformanceEvidence,
  isExactConformanceAnswer,
} from '../src/control/conformance.js';

test('conformance answers allow surrounding whitespace but no extra content', () => {
  assert.equal(isExactConformanceAnswer('\nCONFORMANCE_MAIN_OK\n', 'CONFORMANCE_MAIN_OK'), true);
  assert.equal(isExactConformanceAnswer('details\nCONFORMANCE_MAIN_OK', 'CONFORMANCE_MAIN_OK'), false);
  assert.equal(isExactConformanceAnswer('CONFORMANCE_MAIN_OK\nextra', 'CONFORMANCE_MAIN_OK'), false);
});

test('Maka conformance requires exact normal-mode configuration and one resumed session', () => {
  const surface = { enabled: ['Bash', 'Read', 'Write', 'Edit', 'Glob', 'Grep'], removed: ['Skill'] };
  const fixture = [
    { phase: 'main' as const, type: 'state', data: { kind: 'configured', connectionSlug: 'deepseek', providerType: 'deepseek', modelId: 'deepseek-v4-flash', thinking: 'max', mode: 'normal' } },
    { phase: 'main' as const, type: 'state', data: { kind: 'invocation_result', sessionId: 'session-1', status: 'completed', toolSurface: surface } },
    { phase: 'postflight' as const, type: 'state', data: { kind: 'configured', connectionSlug: 'deepseek', providerType: 'deepseek', modelId: 'deepseek-v4-flash', thinking: 'max', mode: 'normal' } },
    { phase: 'postflight' as const, type: 'state', data: { kind: 'invocation_result', sessionId: 'session-1', status: 'completed', toolSurface: surface } },
  ];
  const expected = { connectionSlug: 'deepseek', model: 'deepseek/deepseek-v4-flash', thinking: 'max' };
  assert.equal(hasMakaConformanceEvidence(fixture, expected), true);
  assert.equal(hasMakaConformanceEvidence(fixture.map((event) => event.data.kind === 'invocation_result' && event.phase === 'postflight'
    ? { ...event, data: { ...event.data, sessionId: 'session-2' } }
    : event), expected), false);
});

test('conformance fixture explicitly prohibits summaries around exact final tokens', () => {
  assert.match(CONFORMANCE_MAIN_PROMPT, /entire final response must be exactly this single line/);
  assert.match(CONFORMANCE_MAIN_PROMPT, /no explanation, result summary/);
  assert.match(CONFORMANCE_POSTFLIGHT_PROMPT, /Do not use tools/);
  assert.match(CONFORMANCE_POSTFLIGHT_PROMPT, /no explanation/);
  assert.match(CONFORMANCE_SWARM_PROMPT, /start two read-only subagents in parallel/);
  assert.match(CONFORMANCE_PRIME_RLM_PROMPT, /exactly two read-only child agents in parallel/);
  assert.match(CONFORMANCE_OMP_TASK_PROMPT, /one batch task call/);
  assert.match(CONFORMANCE_OMP_TASK_PROMPT, /exactly two read-only subagents in parallel/);
  assert.match(CONFORMANCE_GROK_SUBAGENT_PROMPT, /exactly two read-only explore subagents in parallel/);
  assert.match(CONFORMANCE_GROK_SUBAGENT_PROMPT, /Cargo\.toml/);
  assert.match(CONFORMANCE_GROK_SUBAGENT_PROMPT, /README\.md/);
});

test('Grok conformance requires the isolated local surface, resumed session, and two model-pinned children', () => {
  const configured = (phase: 'main' | 'postflight') => ({ phase, type: 'state', data: {
    kind: 'configured', connectionSlug: 'packycode', model: 'grok-4.6', thinking: 'high',
    mode: 'default-subagents', sessionId: 'session-1', toolSurface: { enabled: [
      'get_command_or_subagent_output', 'grep', 'kill_command_or_subagent', 'list_dir',
      'read_file', 'run_terminal_command', 'search_replace', 'spawn_subagent', 'todo_write', 'write',
    ] },
  } });
  const fixture = [
    configured('main'),
    { phase: 'main' as const, type: 'subagent.started', data: { id: 'a' } },
    { phase: 'main' as const, type: 'subagent.started', data: { id: 'b' } },
    { phase: 'main' as const, type: 'subagent.completed', data: { id: 'a' } },
    { phase: 'main' as const, type: 'subagent.completed', data: { id: 'b' } },
    { phase: 'main' as const, type: 'state', data: { kind: 'subagent_summary', subagentCount: 2, subagents: [
      { id: 'a', status: 'completed', resolvedModel: 'grok-4.6' },
      { id: 'b', status: 'completed', resolvedModel: 'grok-4.6' },
    ] } },
    configured('postflight'),
  ];
  assert.equal(hasGrokConformanceEvidence(fixture, { model: 'grok-4.6', thinking: 'high' }), true);
  assert.equal(hasGrokConformanceEvidence(fixture.map((event) => event.phase === 'postflight'
    ? { ...event, data: { ...event.data, sessionId: 'session-2' } } : event), { model: 'grok-4.6', thinking: 'high' }), false);
});

test('OMP conformance requires default Task, one resumed session, and exactly two completed children', () => {
  const configured = (phase: 'main' | 'postflight') => ({
    phase, type: 'state', data: {
      kind: 'configured', provider: 'openai-codex', model: 'gpt-5.6-sol', thinking: 'high',
      mode: 'default-task-capable', sessionId: 'session-1',
      toolSurface: { enabled: ['read', 'bash', 'edit', 'write', 'glob', 'grep', 'task', 'todo'] },
    },
  });
  const fixture = [
    configured('main'),
    { phase: 'main' as const, type: 'subagent.started', data: { id: 'child-a' } },
    { phase: 'main' as const, type: 'subagent.started', data: { id: 'child-b' } },
    { phase: 'main' as const, type: 'subagent.completed', data: { id: 'child-a' } },
    { phase: 'main' as const, type: 'subagent.completed', data: { id: 'child-b' } },
    { phase: 'main' as const, type: 'state', data: {
      kind: 'task_summary', subagentCount: 2,
      subagents: [
        { id: 'child-a', status: 'completed', resolvedModel: 'openai-codex/gpt-5.6-sol' },
        { id: 'child-b', status: 'completed', resolvedModel: 'openai-codex/gpt-5.6-sol' },
      ],
    } },
    configured('postflight'),
  ];
  const expected = { model: 'openai-codex/gpt-5.6-sol', thinking: 'high' };
  assert.equal(hasOmpConformanceEvidence(fixture, expected), true);
  assert.equal(hasOmpConformanceEvidence(fixture.map((event) => event.phase === 'postflight'
    ? { ...event, data: { ...event.data, sessionId: 'session-2' } }
    : event), expected), false);
  assert.equal(hasOmpConformanceEvidence(fixture.map((event) => event.data.kind === 'task_summary'
    ? { ...event, data: { ...event.data, subagents: [
      { id: 'child-a', status: 'completed', resolvedModel: 'openai-codex/gpt-5.6-sol' },
      { id: 'child-b', status: 'failed', resolvedModel: 'openai-codex/gpt-5.6-sol' },
    ] } }
    : event), expected), false);
  assert.equal(hasOmpConformanceEvidence(fixture.map((event) => event.data.kind === 'task_summary'
    ? { ...event, data: { ...event.data, subagents: [
      { id: 'child-a', status: 'completed', resolvedModel: 'openai-codex/gpt-5.6-sol' },
      { id: 'child-b', status: 'completed', resolvedModel: 'openai-codex/gpt-5.5' },
    ] } }
    : event), expected), false);
});

test('Prime conformance requires exact configuration, resumed session, and two done children', () => {
  const configured = (phase: 'main' | 'postflight') => ({
    phase, type: 'state', data: {
      kind: 'configured', provider: 'openai-codex', model: 'gpt-5.6-sol', thinking: 'high',
      mode: 'rlm', sessionId: 'session-1', toolSurface: { enabled: ['ipython'] },
      skillSurface: { enabled: ['agent-message', 'agent-observe', 'attach-image', 'compact', 'edit', 'goal', 'refine', 'rlm-heartbeat', 'skill-creator'] },
    },
  });
  const fixture = [
    configured('main'),
    { phase: 'main' as const, type: 'state', data: {
      kind: 'rlm_summary', subagentCount: 2,
      subagents: [
        { id: 'child-a', status: 'done', repliedSinceTask: true },
        { id: 'child-b', status: 'done', repliedSinceTask: true },
      ],
    } },
    configured('postflight'),
  ];
  const expected = { model: 'openai-codex/gpt-5.6-sol', thinking: 'high' };
  assert.equal(hasPrimeConformanceEvidence(fixture, expected), true);
  assert.equal(hasPrimeConformanceEvidence(fixture.map((event) => event.phase === 'postflight'
    ? { ...event, data: { ...event.data, sessionId: 'session-2' } }
    : event), expected), false);
  assert.equal(hasPrimeConformanceEvidence(fixture.map((event) => event.data.kind === 'rlm_summary'
      ? { ...event, data: { ...event.data, subagents: [
        { id: 'child-a', status: 'done', repliedSinceTask: true },
        { id: 'child-b', status: 'error', repliedSinceTask: true },
      ] } }
    : event), expected), false);
});

test('Swarm conformance requires at least two distinct completed subagents', () => {
  const completeFixture = [
    { type: 'subagent.spawned', data: { subagentId: 'agent-0' } },
    { type: 'subagent.spawned', data: { subagentId: 'agent-1' } },
    { type: 'subagent.completed', data: { subagentId: 'agent-0' } },
    { type: 'subagent.completed', data: { subagentId: 'agent-1' } },
    {
      type: 'state',
      data: {
        kind: 'swarm_summary',
        subagentCount: 2,
        subagents: [
          { id: 'agent-0', status: 'completed' },
          { id: 'agent-1', status: 'completed' },
        ],
      },
    },
  ];
  assert.equal(hasKimiSwarmEvidence(completeFixture), true);
  assert.equal(hasKimiSwarmEvidence(completeFixture.filter((event) => event.data?.subagentId !== 'agent-1')), false);
  assert.equal(hasKimiSwarmEvidence(completeFixture.map((event) => (
    event.type === 'state'
      ? { ...event, data: { ...event.data, subagents: [{ id: 'agent-0', status: 'completed' }, { id: 'agent-1', status: 'failed' }] } }
      : event
  ))), false);
});
