import assert from 'node:assert/strict';
import { pathToFileURL } from 'node:url';
import test from 'node:test';

import { projectPath } from '../src/control/paths.js';

test('Pi streaming events retain deltas but omit redundant cumulative snapshots', async () => {
  const module = await import(pathToFileURL(projectPath('src/worker/pi-events.mjs')).href) as {
    compactPiEvent<T>(event: T): T;
  };
  const event = {
    type: 'message_update',
    sequence: 7,
    assistantMessageEvent: {
      type: 'thinking_delta',
      contentIndex: 0,
      delta: 'new reasoning bytes',
      partial: { role: 'assistant', content: [{ type: 'thinking', thinking: 'large cumulative state' }] },
    },
    message: { role: 'assistant', content: [{ type: 'thinking', thinking: 'large cumulative state' }] },
  };

  assert.deepEqual(module.compactPiEvent(event), {
    type: 'message_update',
    sequence: 7,
    assistantMessageEvent: {
      type: 'thinking_delta',
      contentIndex: 0,
      delta: 'new reasoning bytes',
    },
  });
  assert.equal(event.assistantMessageEvent.partial.content[0]?.thinking, 'large cumulative state');
});

test('Pi terminal message events remain complete', async () => {
  const module = await import(pathToFileURL(projectPath('src/worker/pi-events.mjs')).href) as {
    compactPiEvent<T>(event: T): T;
  };
  const event = {
    type: 'message_end',
    message: { role: 'assistant', content: [{ type: 'text', text: 'final answer' }], usage: { output: 2 } },
  };
  assert.equal(module.compactPiEvent(event), event);
});
