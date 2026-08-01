import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import test from 'node:test';

import { projectPath } from '../src/control/paths.js';

interface RepositoryRecord {
  readonly github: string;
  readonly default_branch_tip_at_cutoff: string;
  readonly endpoints: Readonly<Record<string, string>>;
  readonly pinned_dependency_commits: readonly string[];
  readonly allowed_roots: readonly string[];
  readonly initial_checkout: string;
}

interface CorpusManifest {
  readonly schema_version: number;
  readonly case_id: string;
  readonly cutoff: string;
  readonly repositories: readonly RepositoryRecord[];
}

async function load(caseId: string): Promise<CorpusManifest> {
  return JSON.parse(
    await readFile(projectPath('cases', `${caseId}.corpus.json`), 'utf8'),
  ) as CorpusManifest;
}

function assertSha(value: string): void {
  assert.match(value, /^[0-9a-f]{40}$/);
}

function assertManifest(manifest: CorpusManifest): void {
  assert.equal(manifest.schema_version, 1);
  assert.equal(manifest.repositories.length, 24);
  assert.deepEqual(
    [...manifest.repositories.map((repository) => repository.github)].sort(),
    manifest.repositories.map((repository) => repository.github),
  );

  for (const repository of manifest.repositories) {
    assertSha(repository.default_branch_tip_at_cutoff);
    assertSha(repository.initial_checkout);
    assert.ok(repository.allowed_roots.includes(repository.initial_checkout));
    for (const sha of repository.allowed_roots) assertSha(sha);
    for (const sha of repository.pinned_dependency_commits) assertSha(sha);
    for (const sha of Object.values(repository.endpoints)) assertSha(sha);
  }
}

test('commit-review corpus contains only its own endpoint set', async () => {
  const manifest = await load('commit-review');
  assertManifest(manifest);
  assert.equal(manifest.case_id, 'commit-review');
  assert.equal(manifest.cutoff, '2025-02-10T03:36:49Z');
  const tikv = manifest.repositories.find((repository) => repository.github === 'tikv/tikv');
  assert.deepEqual(tikv?.endpoints, {
    head: '5a4166e29d2fae21cefe645d2bd7dcf1226c9d41',
    parent: '7bc7720aab076898a1049002a0f5216b18e6a58a',
  });
});

test('range-review corpus contains both release endpoints', async () => {
  const manifest = await load('range-review');
  assertManifest(manifest);
  assert.equal(manifest.case_id, 'range-review');
  assert.equal(manifest.cutoff, '2026-04-14T09:22:47Z');
  const tikv = manifest.repositories.find((repository) => repository.github === 'tikv/tikv');
  assert.deepEqual(tikv?.endpoints, {
    'v8.5.2': 'a150e4569fda1c64763fda297f4e09775759de4a',
    'v8.5.6': '74a92daaed2c91b11c6253593e471cd725a7b3d4',
  });
});
