import { readFile } from 'node:fs/promises';

import { runCommand } from './subprocess.js';

export interface DockerImageProvenance {
  readonly reference: string;
  readonly id: string;
  readonly architecture: string;
  readonly os: string;
  readonly size: number;
  readonly rootfsLayers: readonly string[];
  readonly repoDigests: readonly string[];
}

interface InspectImage {
  readonly Id: string;
  readonly Architecture: string;
  readonly Os: string;
  readonly Size: number;
  readonly RootFS: { readonly Layers: readonly string[] };
  readonly RepoDigests?: readonly string[];
}

export async function inspectImage(reference: string): Promise<DockerImageProvenance> {
  const { stdout } = await runCommand('docker', ['image', 'inspect', reference]);
  const parsed = JSON.parse(stdout) as InspectImage[];
  const image = parsed[0];
  if (image === undefined) throw new Error(`Docker image not found: ${reference}`);
  if (image.Os !== 'linux' || image.Architecture !== 'amd64') {
    throw new Error(`Image ${reference} is ${image.Os}/${image.Architecture}, expected linux/amd64`);
  }
  return {
    reference,
    id: image.Id,
    architecture: image.Architecture,
    os: image.Os,
    size: image.Size,
    rootfsLayers: [...image.RootFS.Layers],
    repoDigests: [...(image.RepoDigests ?? [])],
  };
}

export async function createTrialContainer(input: {
  readonly name: string;
  readonly image: string;
  readonly runId: string;
}): Promise<string> {
  const { stdout } = await runCommand('docker', [
    'create',
    '--name', input.name,
    '--hostname', 'trial',
    '--label', `tikv-ai-review.run_id=${input.runId}`,
    '--network', 'bridge',
    '--cap-drop', 'ALL',
    '--cap-add', 'NET_ADMIN',
    '--cap-add', 'NET_RAW',
    '--security-opt', 'no-new-privileges',
    '--pids-limit', '4096',
    input.image,
    'sleep', 'infinity',
  ]);
  return stdout.trim();
}

export async function startContainer(name: string): Promise<void> {
  await runCommand('docker', ['start', name]);
}

export async function removeContainer(name: string): Promise<void> {
  await runCommand('docker', ['rm', '--force', '--volumes', name], { allowExitCodes: [1] });
}

export async function stopContainer(name: string, seconds = 60): Promise<void> {
  await runCommand('docker', ['stop', '--time', String(seconds), name], { allowExitCodes: [1] });
}

export async function killContainer(name: string): Promise<void> {
  await runCommand('docker', ['kill', name], { allowExitCodes: [1] });
}

export async function copyIntoContainer(name: string, source: string, destination: string): Promise<void> {
  await runCommand('docker', ['cp', source, `${name}:${destination}`]);
}

export async function copyFromContainer(name: string, source: string, destination: string): Promise<void> {
  await runCommand('docker', ['cp', `${name}:${source}`, destination]);
}

export async function containerPid(name: string): Promise<number> {
  const { stdout } = await runCommand('docker', ['inspect', '--format', '{{.State.Pid}}', name]);
  const pid = Number.parseInt(stdout.trim(), 10);
  if (!Number.isSafeInteger(pid) || pid <= 0) throw new Error(`Container ${name} has no running PID`);
  return pid;
}

export interface ResourceSnapshot {
  readonly cpu: string;
  readonly io: string;
  readonly network: string;
}

export async function readResourceSnapshot(pid: number): Promise<ResourceSnapshot> {
  const cgroup = await readFile(`/proc/${pid}/cgroup`, 'utf8');
  const unified = cgroup.split('\n').find((line) => line.startsWith('0::'));
  if (unified === undefined) throw new Error(`No cgroup v2 entry for container PID ${pid}`);
  const relative = unified.slice(3);
  const root = `/sys/fs/cgroup${relative}`;
  const [cpu, io, network] = await Promise.all([
    readFile(`${root}/cpu.stat`, 'utf8'),
    readFile(`${root}/io.stat`, 'utf8').catch(() => ''),
    readFile(`/proc/${pid}/net/dev`, 'utf8'),
  ]);
  return { cpu, io, network };
}

export async function workspacePatch(name: string): Promise<string> {
  const script = [
    'set -euo pipefail',
    'for repo in /workspace/*; do',
    '  test -d "$repo/.git" || continue',
    '  name=${repo##*/}',
    '  git -C "$repo" diff --binary --src-prefix="a/$name/" --dst-prefix="b/$name/" HEAD',
    '  while IFS= read -r -d "" path; do',
    '    (cd /workspace && git diff --no-index --binary --no-ext-diff --src-prefix="a/" --dst-prefix="b/" -- /dev/null "$name/$path" || test $? = 1)',
    '  done < <(git -C "$repo" ls-files --others --exclude-standard -z)',
    'done',
  ].join('\n');
  const { stdout } = await runCommand('docker', ['exec', name, 'bash', '-lc', script]);
  return stdout;
}
