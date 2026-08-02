import assert from 'node:assert/strict';
import test from 'node:test';

import { isExactConformanceAnswer } from '../src/control/conformance.js';

test('conformance answers allow surrounding whitespace but no extra content', () => {
  assert.equal(isExactConformanceAnswer('\nCONFORMANCE_MAIN_OK\n', 'CONFORMANCE_MAIN_OK'), true);
  assert.equal(isExactConformanceAnswer('details\nCONFORMANCE_MAIN_OK', 'CONFORMANCE_MAIN_OK'), false);
  assert.equal(isExactConformanceAnswer('CONFORMANCE_MAIN_OK\nextra', 'CONFORMANCE_MAIN_OK'), false);
});
