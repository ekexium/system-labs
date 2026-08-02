import assert from 'node:assert/strict';
import test from 'node:test';

import {
  CONFORMANCE_MAIN_PROMPT,
  CONFORMANCE_POSTFLIGHT_PROMPT,
  CONFORMANCE_SWARM_PROMPT,
  hasKimiSwarmEvidence,
  isExactConformanceAnswer,
} from '../src/control/conformance.js';

test('conformance answers allow surrounding whitespace but no extra content', () => {
  assert.equal(isExactConformanceAnswer('\nCONFORMANCE_MAIN_OK\n', 'CONFORMANCE_MAIN_OK'), true);
  assert.equal(isExactConformanceAnswer('details\nCONFORMANCE_MAIN_OK', 'CONFORMANCE_MAIN_OK'), false);
  assert.equal(isExactConformanceAnswer('CONFORMANCE_MAIN_OK\nextra', 'CONFORMANCE_MAIN_OK'), false);
});

test('conformance fixture explicitly prohibits summaries around exact final tokens', () => {
  assert.match(CONFORMANCE_MAIN_PROMPT, /entire final response must be exactly this single line/);
  assert.match(CONFORMANCE_MAIN_PROMPT, /no explanation, result summary/);
  assert.match(CONFORMANCE_POSTFLIGHT_PROMPT, /Do not use tools/);
  assert.match(CONFORMANCE_POSTFLIGHT_PROMPT, /no explanation/);
  assert.match(CONFORMANCE_SWARM_PROMPT, /start two read-only subagents in parallel/);
});

test('Swarm conformance requires both lifecycle events and a non-empty summary', () => {
  const lifecycle = { type: 'subagent.started' };
  const nonEmptySummary = { type: 'state', data: { kind: 'swarm_summary', subagentCount: 2 } };
  assert.equal(hasKimiSwarmEvidence([lifecycle, nonEmptySummary]), true);
  assert.equal(hasKimiSwarmEvidence([{ type: 'state', data: { kind: 'swarm_summary', subagentCount: 0 } }]), false);
  assert.equal(hasKimiSwarmEvidence([nonEmptySummary]), false);
});
