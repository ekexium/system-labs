import assert from 'node:assert/strict';
import { mkdtemp, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

import {
  createArtifactRunDirectory,
  createRunId,
  writeArtifactJson,
  writeArtifactText,
} from '../src/control/artifact-store.js';

test('run IDs are timestamped and unique', () => {
  const date = new Date('2026-08-01T12:34:56.000Z');
  const first = createRunId(date);
  const second = createRunId(date);
  assert.match(first, /^20260801T123456Z-[0-9a-f-]{36}$/);
  assert.notEqual(first, second);
});

test('artifact files are exclusive and cannot be overwritten', async () => {
  const root = await mkdtemp(join(tmpdir(), 'tikv-19891-artifacts-'));
  try {
    const run = await createArtifactRunDirectory({ runId: 'test-run', artifactRoot: root });
    await writeArtifactText(run, 'final-answer.txt', 'answer\n');
    await writeArtifactJson(run, 'judge/result.json', { score: 3 });

    assert.equal(await readFile(join(run.path, 'final-answer.txt'), 'utf8'), 'answer\n');
    await assert.rejects(
      writeArtifactText(run, 'final-answer.txt', 'replacement'),
      /EEXIST/,
    );
    await assert.rejects(
      createArtifactRunDirectory({ runId: 'test-run', artifactRoot: root }),
      /EEXIST/,
    );
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('artifact paths cannot escape the run directory', async () => {
  const root = await mkdtemp(join(tmpdir(), 'tikv-19891-artifacts-'));
  try {
    const run = await createArtifactRunDirectory({ runId: 'safe', artifactRoot: root });
    await assert.rejects(writeArtifactText(run, '../escape', 'bad'), /Invalid artifact path/);
    await assert.rejects(writeArtifactText(run, '/absolute', 'bad'), /Invalid artifact path/);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});
