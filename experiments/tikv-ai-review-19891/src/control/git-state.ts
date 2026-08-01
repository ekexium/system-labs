import { createHash } from 'node:crypto';
import { lstat, readFile, readlink } from 'node:fs/promises';
import { relative, resolve, sep } from 'node:path';

import { projectRoot } from './paths.js';
import { runCommand } from './subprocess.js';

export interface UntrackedFileState {
  readonly path: string;
  readonly kind: 'file' | 'symlink';
  readonly size: number;
  readonly sha256: string;
}

export interface GitState {
  readonly repositoryRoot: string;
  readonly controlPath: string;
  readonly commit: string;
  readonly dirty: boolean;
  readonly statusPorcelainV1: string;
  readonly patch: string;
  readonly patchSha256: string;
  readonly untrackedFiles: readonly UntrackedFileState[];
}

function sha256(content: string | Buffer): string {
  return createHash('sha256').update(content).digest('hex');
}

function assertSafeRelativePath(path: string): void {
  if (path.length === 0 || path === '.' || path === '..' || path.startsWith(`..${sep}`)) {
    throw new Error(`Control path must be a non-root repository subdirectory: ${path}`);
  }
}

async function untrackedState(repositoryRoot: string, path: string): Promise<UntrackedFileState> {
  const absolute = resolve(repositoryRoot, path);
  const stat = await lstat(absolute);
  if (stat.isSymbolicLink()) {
    const target = await readlink(absolute);
    return {
      path,
      kind: 'symlink',
      size: Buffer.byteLength(target),
      sha256: sha256(target),
    };
  }
  if (!stat.isFile()) {
    throw new Error(`Unsupported untracked filesystem entry: ${path}`);
  }
  const content = await readFile(absolute);
  return {
    path,
    kind: 'file',
    size: content.byteLength,
    sha256: sha256(content),
  };
}

export async function captureGitState(input: {
  readonly repositoryRoot: string;
  readonly controlPath: string;
}): Promise<GitState> {
  const repositoryRoot = resolve(input.repositoryRoot);
  const controlPath = input.controlPath;
  assertSafeRelativePath(controlPath);

  const [{ stdout: commitOut }, { stdout: status }, { stdout: trackedPatch }, { stdout: untrackedOut }] =
    await Promise.all([
      runCommand('git', ['rev-parse', 'HEAD'], { cwd: repositoryRoot }),
      runCommand(
        'git',
        ['status', '--porcelain=v1', '-z', '--untracked-files=all', '--', controlPath],
        { cwd: repositoryRoot },
      ),
      runCommand('git', ['diff', '--binary', 'HEAD', '--', controlPath], {
        cwd: repositoryRoot,
      }),
      runCommand(
        'git',
        ['ls-files', '--others', '--exclude-standard', '-z', '--', controlPath],
        { cwd: repositoryRoot },
      ),
    ]);

  const untrackedPaths = untrackedOut.split('\0').filter((path) => path.length > 0).sort();
  const untrackedFiles = await Promise.all(
    untrackedPaths.map((path) => untrackedState(repositoryRoot, path)),
  );
  const untrackedPatches: string[] = [];
  for (const path of untrackedPaths) {
    const { stdout } = await runCommand(
      'git',
      ['diff', '--no-index', '--binary', '--no-ext-diff', '--', '/dev/null', path],
      { cwd: repositoryRoot, allowExitCodes: [1] },
    );
    if (stdout.length > 0) untrackedPatches.push(stdout);
  }

  const patch = [trackedPatch, ...untrackedPatches]
    .filter((part) => part.length > 0)
    .join('\n');

  return {
    repositoryRoot,
    controlPath,
    commit: commitOut.trim(),
    dirty: status.length > 0,
    statusPorcelainV1: status,
    patch,
    patchSha256: sha256(patch),
    untrackedFiles,
  };
}

export async function captureExperimentGitState(): Promise<GitState> {
  const { stdout } = await runCommand('git', ['rev-parse', '--show-toplevel'], {
    cwd: projectRoot,
  });
  const repositoryRoot = stdout.trim();
  const controlPath = relative(repositoryRoot, projectRoot);
  return captureGitState({ repositoryRoot, controlPath });
}
