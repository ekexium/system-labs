import assert from 'node:assert/strict';
import test from 'node:test';

import { providerSuffixes, splitTsharkFields, tsharkFieldsCommand } from '../src/control/network-capture.js';
import type { AgentDefinition } from '../src/shared/types.js';

const CODEX_AGENT: AgentDefinition = {
  id: 'codex-gpt-5.6-sol',
  adapter: 'codex',
  model: 'gpt-5.6-sol',
  supportedThinking: ['high', 'max', 'ultra'],
};

test('tshark capture requests its documented tab separator', () => {
  const command = tsharkFieldsCommand();
  assert.match(command, /-E separator=\/t /);
  assert.doesNotMatch(command, /separator=['"]?\\t/);
});

test('tshark field parsing rejects malformed separators instead of inventing empty fields', () => {
  const valid = '1785646182.400\t203.0.113.1\t\t443\t\tapi.deepseek.com\t203.0.113.1\t\t0\tapi.deepseek.com';
  assert.equal(splitTsharkFields(valid).length, 10);
  assert.throws(
    () => splitTsharkFields(valid.replaceAll('\t', '\\')),
    /emitted 1 fields, expected 10/,
  );
});

test('Codex provider classification includes its observed OpenAI content endpoints', () => {
  assert.deepEqual(providerSuffixes(CODEX_AGENT), [
    'openai.com', 'chatgpt.com', 'oaiusercontent.com',
  ]);
});
