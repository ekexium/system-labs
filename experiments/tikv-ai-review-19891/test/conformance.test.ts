import assert from 'node:assert/strict';
import test from 'node:test';

import {
  CONFORMANCE_MAIN_PROMPT,
  CONFORMANCE_POSTFLIGHT_PROMPT,
  CONFORMANCE_SWARM_PROMPT,
  hasKimiSwarmEvidence,
  hasMakaConformanceEvidence,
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
