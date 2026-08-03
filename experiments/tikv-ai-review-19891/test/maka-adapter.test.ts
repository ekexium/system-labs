import assert from 'node:assert/strict';
import { pathToFileURL } from 'node:url';
import test from 'node:test';

import { projectPath } from '../src/control/paths.js';

interface MakaAdapterModule {
  assertMakaThinking(config: { model: string; connectionSlug?: string; thinking: string }, variants: (provider: string, model: string) => readonly string[]): { modelId: string };
  filterMakaToolSurface(tools: Array<{ name: string }>): { removed: string[] };
  summarizeMakaUsage(events: readonly Record<string, unknown>[]): Record<string, number> | undefined;
  createMakaAdapter(config: { model: string; connectionSlug?: string; thinking: string }, overrides: Record<string, unknown>): Promise<{
    runMain(prompt: string): Promise<void>;
    runPostflight(prompt: string): Promise<void>;
  }>;
}

const maka = await import(pathToFileURL(projectPath('src/worker/maka-adapter.mjs')).href) as MakaAdapterModule;
const { assertMakaThinking, filterMakaToolSurface, summarizeMakaUsage } = maka;

const variants = (provider: string, model: string): readonly string[] => {
  if (provider === 'openai-codex' && model === 'gpt-5.6-sol') return ['off', 'low', 'medium', 'high', 'xhigh'];
  if (provider === 'deepseek' && model === 'deepseek-v4-flash') return ['high', 'max'];
  if (provider === 'kimi-coding-plan' && model === 'k3') return ['max'];
  return [];
};

test('Maka thinking preflight rejects values upstream would silently drop', () => {
  assert.throws(
    () => assertMakaThinking({ model: 'openai-codex/gpt-5.6-sol', connectionSlug: 'codex-subscription', thinking: 'max' }, variants),
    /no fallback is allowed/,
  );
  assert.throws(
    () => assertMakaThinking({ model: 'kimi-coding-plan/k3', connectionSlug: 'kimi-coding-plan', thinking: 'high' }, variants),
    /no fallback is allowed/,
  );
  assert.equal(
    assertMakaThinking({ model: 'deepseek/deepseek-v4-flash', connectionSlug: 'deepseek', thinking: 'max' }, variants).modelId,
    'deepseek-v4-flash',
  );
});

test('Maka normal mode removes skill, automation, web, and MCP surfaces in place', () => {
  const tools = [
    'Bash', 'Read', 'Write', 'Edit', 'Glob', 'Grep',
    'Skill', 'SkillSearch', 'Automation', 'WebSearch', 'FetchURL', 'mcp__server__read',
  ].map((name) => ({ name }));
  const result = filterMakaToolSurface(tools);
  assert.deepEqual(tools.map((tool) => tool.name), ['Bash', 'Read', 'Write', 'Edit', 'Glob', 'Grep']);
  assert.deepEqual(result.removed, ['Automation', 'FetchURL', 'Skill', 'SkillSearch', 'WebSearch', 'mcp__server__read']);
});

test('Maka usage preserves totals across native token events', () => {
  assert.deepEqual(summarizeMakaUsage([
    { type: 'text_complete', text: 'done' },
    { type: 'token_usage', input: 10, output: 2, total: 12, costUsd: 0.1, contextRemaining: 99 },
    { type: 'token_usage', input: 20, output: 3, total: 23, costUsd: 0.2, contextRemaining: 80 },
  ]), {
    eventCount: 2, input: 30, output: 5, total: 35, costUsd: 0.30000000000000004,
    contextRemaining: 80,
  });
});

test('Maka adapter freezes InvocationResult output and resumes the same session', async () => {
  const emitted: Array<{ type: string; payload: Record<string, unknown> }> = [];
  const calls: string[][] = [];
  const nativeTools = ['Bash', 'Read', 'Write', 'Edit', 'Glob', 'Grep', 'Skill', 'Automation', 'WebSearch']
    .map((name) => ({ name }));
  const modules = {
    thinkingVariantsForModel: variants,
    createContext: async (input: { runtimeInvocationObserver?: (result: Record<string, unknown>) => Promise<void> }) => ({
      tools: nativeTools,
      target: { connection: { slug: 'deepseek' }, model: 'deepseek-v4-flash' },
      runtime: {
        createSession: async () => ({ id: 'session-1' }),
        sendMessage: (_sessionId: string, message: { text: string }) => (async function* events() {
          yield { type: 'tool_start', toolUseId: 'tool-1', toolName: 'Read', args: {} };
          yield { type: 'tool_result', toolUseId: 'tool-1', isError: false, content: [] };
          yield { type: 'token_usage', input: 10, output: 2, total: 12 };
          await input.runtimeInvocationObserver?.({
            invocationId: `invocation-${message.text}`, sessionId: 'session-1',
            status: 'completed', finalOutput: `final:${message.text}`,
          });
        }()),
      },
      close: async () => {},
    }),
    runMakaTextCli: async (args: string[], overrides: {
      createContext(input: Record<string, unknown>): Promise<{ runtime: {
        createSession(input: Record<string, unknown>): Promise<{ id: string }>;
        sendMessage(sessionId: string, input: { text: string }): AsyncIterable<unknown>;
      } }>;
      writeStdout(text: string): void;
    }) => {
      calls.push([...args]);
      let observed: Record<string, unknown> | undefined;
      const context = await overrides.createContext({
        runtimeInvocationObserver: (result: Record<string, unknown>) => { observed = result; },
      });
      const resumed = args.includes('--resume');
      const sessionId = resumed ? args[args.indexOf('--resume') + 1]! : (await context.runtime.createSession({})).id;
      for await (const _event of context.runtime.sendMessage(sessionId, { text: args[0]! })) { /* consume */ }
      assert.equal(observed?.status, 'completed');
      overrides.writeStdout(`${String(observed?.finalOutput)}\n`);
      return 0;
    },
  };
  const adapter = await maka.createMakaAdapter({
    model: 'deepseek/deepseek-v4-flash', connectionSlug: 'deepseek', thinking: 'max',
  }, {
    modules,
    emit: (type: string, payload: Record<string, unknown>) => emitted.push({ type, payload }),
  });
  await adapter.runMain('main');
  await adapter.runPostflight('postflight');
  assert.deepEqual(calls[1]?.slice(-2), ['--resume', 'session-1']);
  assert.deepEqual(emitted.filter((event) => event.type === 'final').map((event) => event.payload.text), [
    'final:main', 'final:postflight',
  ]);
  assert.deepEqual(nativeTools.map((tool) => tool.name), ['Bash', 'Read', 'Write', 'Edit', 'Glob', 'Grep']);
});
