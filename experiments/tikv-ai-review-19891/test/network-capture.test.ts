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

test('Maka network classification follows the selected connection provider', () => {
  const base = { adapter: 'maka', supportedThinking: ['high'] } as const;
  assert.deepEqual(providerSuffixes({
    ...base, id: 'maka-gpt-5.6-sol', model: 'openai-codex/gpt-5.6-sol', connectionSlug: 'codex-subscription',
  }), ['openai.com', 'chatgpt.com', 'oaiusercontent.com']);
  assert.deepEqual(providerSuffixes({
    ...base, id: 'maka-deepseek-v4-flash', model: 'deepseek/deepseek-v4-flash', connectionSlug: 'deepseek',
  }), ['deepseek.com']);
  assert.deepEqual(providerSuffixes({
    ...base, id: 'maka-kimi-k3', model: 'kimi-coding-plan/k3', connectionSlug: 'kimi-coding-plan',
  }), ['kimi.com', 'moonshot.cn']);
});

test('Prime OpenAI subscription classification includes observed content endpoints', () => {
  assert.deepEqual(providerSuffixes({
    id: 'prime-gpt-5.6-sol', adapter: 'prime', model: 'openai-codex/gpt-5.6-sol', supportedThinking: ['high'],
  }), ['openai.com', 'chatgpt.com', 'oaiusercontent.com']);
});

test('OMP OpenAI subscription classification includes observed content endpoints', () => {
  assert.deepEqual(providerSuffixes({
    id: 'omp-gpt-5.6-sol', adapter: 'omp', model: 'openai-codex/gpt-5.6-sol', supportedThinking: ['high'],
  }), ['openai.com', 'chatgpt.com', 'oaiusercontent.com']);
});

test('Pi OpenRouter ox-alpha classification uses OpenRouter domains', () => {
  assert.deepEqual(providerSuffixes({
    id: 'pi-openrouter-ox-alpha', adapter: 'pi', model: 'openrouter/stealth/ox-alpha',
    supportedThinking: ['high'],
  }), ['openrouter.ai']);
});

test('Grok official plan classification uses xAI domains', () => {
  assert.deepEqual(providerSuffixes({
    id: 'grok-build-grok-4.6', adapter: 'grok', model: 'grok-4.6',
    connectionSlug: 'official', supportedThinking: ['high'],
  }), ['x.ai', 'grok.com']);
});

test('Grok PackyCode classification remains limited to the historical proxy domain', () => {
  assert.deepEqual(providerSuffixes({
    id: 'grok-build-grok-4.6', adapter: 'grok', model: 'grok-4.6',
    connectionSlug: 'packycode', supportedThinking: ['high'],
  }), ['api.fan']);
});
