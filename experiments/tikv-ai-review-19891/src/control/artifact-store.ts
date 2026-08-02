import { randomUUID } from 'node:crypto';
import { mkdir, writeFile } from 'node:fs/promises';
import { join } from 'node:path';

import { projectPath } from './paths.js';

export interface ArtifactRunDirectory {
  readonly runId: string;
  readonly path: string;
}

function timestampForId(date: Date): string {
  return date.toISOString().replaceAll('-', '').replaceAll(':', '').replace('.000Z', 'Z');
}

export function createRunId(now = new Date()): string {
  return `${timestampForId(now)}-${randomUUID()}`;
}

export async function createArtifactRunDirectory(input: {
  readonly runId?: string;
  readonly artifactRoot?: string;
} = {}): Promise<ArtifactRunDirectory> {
  const runId = input.runId ?? createRunId();
  if (!/^[A-Za-z0-9][A-Za-z0-9._-]{0,199}$/.test(runId)) {
    throw new Error(`Invalid run_id: ${runId}`);
  }

  const artifactRoot = input.artifactRoot ?? projectPath('artifacts');
  await mkdir(artifactRoot, { recursive: true, mode: 0o700 });
  const path = join(artifactRoot, runId);
  await mkdir(path, { mode: 0o700 });
  return { runId, path };
}

export async function createChildArtifactDirectory(
  parent: ArtifactRunDirectory,
  relativeParent: string,
  childId = createRunId(),
): Promise<ArtifactRunDirectory> {
  if (
    relativeParent.length === 0 ||
    relativeParent.startsWith('/') ||
    relativeParent.split('/').some((part) => part === '' || part === '.' || part === '..')
  ) {
    throw new Error(`Invalid artifact parent path: ${relativeParent}`);
  }
  if (!/^[A-Za-z0-9][A-Za-z0-9._-]{0,199}$/.test(childId)) {
    throw new Error(`Invalid child artifact ID: ${childId}`);
  }
  const parentPath = join(parent.path, relativeParent);
  await mkdir(parentPath, { recursive: true, mode: 0o700 });
  const path = join(parentPath, childId);
  await mkdir(path, { mode: 0o700 });
  return { runId: childId, path };
}

export async function writeArtifactText(
  run: ArtifactRunDirectory,
  relativePath: string,
  content: string | Uint8Array,
): Promise<void> {
  if (
    relativePath.length === 0 ||
    relativePath.startsWith('/') ||
    relativePath.split('/').some((part) => part === '' || part === '.' || part === '..')
  ) {
    throw new Error(`Invalid artifact path: ${relativePath}`);
  }
  const path = join(run.path, relativePath);
  const parent = path.slice(0, path.lastIndexOf('/'));
  await mkdir(parent, { recursive: true, mode: 0o700 });
  await writeFile(path, content, { flag: 'wx', mode: 0o600 });
}

export async function writeArtifactJson(
  run: ArtifactRunDirectory,
  relativePath: string,
  value: unknown,
): Promise<void> {
  await writeArtifactText(run, relativePath, `${JSON.stringify(value, null, 2)}\n`);
}

export class ArtifactWriter {
  readonly directory: string;
  constructor(private readonly run: ArtifactRunDirectory) { this.directory = run.path; }
  writeTextExclusive(relativePath: string, content: string | Uint8Array): Promise<void> {
    return writeArtifactText(this.run, relativePath, content);
  }
  writeJsonExclusive(relativePath: string, value: unknown): Promise<void> {
    return writeArtifactJson(this.run, relativePath, value);
  }
}

export class ArtifactStore {
  constructor(private readonly root: string) {}
  async create(runId: string): Promise<ArtifactWriter> {
    return new ArtifactWriter(await createArtifactRunDirectory({ runId, artifactRoot: this.root }));
  }
}
