import { randomUUID } from 'node:crypto';
import { chmod, mkdir, mkdtemp, open, readFile, rename, rm, stat, writeFile } from 'node:fs/promises';
import { homedir, tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import type { AgentDefinition } from '../shared/types.js';
import { copyFromContainer, copyIntoContainer } from './docker.js';
import { runCommand } from './subprocess.js';

export interface StagedAuthentication {
  readonly root: string;
  readonly secretMaterial: readonly unknown[];
  readonly environment: Readonly<Record<string, string>>;
  readonly description: {
    readonly kind: string; readonly source: string; readonly stagedFiles: readonly string[];
    readonly refreshWriteback: 'provider-entry-merge' | 'atomic-file-replace';
  };
  install(container: string): Promise<void>;
  writeBack(container: string): Promise<'unchanged' | 'updated'>;
  dispose(): Promise<void>;
}

type JsonObject = Record<string, unknown>;
function object(value: unknown, label: string): JsonObject {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) throw new Error(`${label} must be a JSON object`);
  return value as JsonObject;
}
async function readJson(path: string): Promise<JsonObject> {
  return object(JSON.parse(await readFile(path, 'utf8')) as unknown, path);
}
async function replaceJson(path: string, value: unknown): Promise<void> {
  const mode = (await stat(path)).mode & 0o777;
  const temporary = join(dirname(path), `.${randomUUID()}.tmp`);
  const handle = await open(temporary, 'wx', 0o600);
  try {
    await handle.writeFile(`${JSON.stringify(value, null, 2)}\n`);
    await handle.sync();
  } finally { await handle.close(); }
  await chmod(temporary, mode);
  await rename(temporary, path);
  const directory = await open(dirname(path), 'r');
  try { await directory.sync(); } finally { await directory.close(); }
}
function equal(left: unknown, right: unknown): boolean { return JSON.stringify(left) === JSON.stringify(right); }
type AuthenticationDirectory = '.pi' | '.codex' | '.kimi-code';

async function install(
  root: string,
  container: string,
  authenticationDirectory: AuthenticationDirectory,
): Promise<void> {
  await copyIntoContainer(container, `${join(root, 'home/node')}/.`, '/home/node/');
  const containerDirectory = `/home/node/${authenticationDirectory}`;
  await runCommand('docker', [
    'exec', '--user', 'node', container,
    'find', containerDirectory, '-type', 'd', '-exec', 'chmod', '700', '{}', '+',
  ]);
  await runCommand('docker', [
    'exec', '--user', 'node', container,
    'find', containerDirectory, '-type', 'f', '-exec', 'chmod', '600', '{}', '+',
  ]);
}

export async function stageAuthentication(agent: AgentDefinition): Promise<StagedAuthentication> {
  const root = await mkdtemp(join(tmpdir(), 'tikv-19891-auth-'));
  const home = join(root, 'home/node');
  await mkdir(home, { recursive: true, mode: 0o700 });

  if (agent.adapter === 'pi') {
    const provider = agent.model.split('/', 1)[0];
    if (provider === undefined || provider === '') throw new Error(`Invalid Pi model: ${agent.model}`);
    const hostPath = join(homedir(), '.pi/agent/auth.json');
    const host = await readJson(hostPath);
    const credential = host[provider];
    if (credential === undefined) throw new Error(`Pi authentication for ${provider} is unavailable`);
    const directory = join(home, '.pi/agent');
    await mkdir(directory, { recursive: true, mode: 0o700 });
    await writeFile(join(directory, 'auth.json'), `${JSON.stringify({ [provider]: credential }, null, 2)}\n`, { mode: 0o600 });
    await writeFile(join(directory, 'settings.json'), `${JSON.stringify({ enableInstallTelemetry: false, defaultProjectTrust: 'never' }, null, 2)}\n`, { mode: 0o600 });
    return {
      root, secretMaterial: [credential], environment: {},
      description: { kind: `pi:${provider}`, source: '~/.pi/agent/auth.json', stagedFiles: ['.pi/agent/auth.json', '.pi/agent/settings.json'], refreshWriteback: 'provider-entry-merge' },
      install: (container) => install(root, container, '.pi'),
      writeBack: async (container) => {
        const path = join(root, 'refreshed.json');
        await copyFromContainer(container, '/home/node/.pi/agent/auth.json', path);
        const refreshed = (await readJson(path))[provider];
        if (refreshed === undefined) throw new Error(`Refreshed Pi auth omitted ${provider}`);
        const current = await readJson(hostPath);
        if (equal(current[provider], refreshed)) return 'unchanged';
        if (!equal(current[provider], credential)) throw new Error(`Host Pi credential for ${provider} changed concurrently`);
        await replaceJson(hostPath, { ...current, [provider]: refreshed });
        return 'updated';
      },
      dispose: () => rm(root, { recursive: true, force: true }),
    };
  }

  if (agent.adapter === 'mock') {
    return {
      root, secretMaterial: [], environment: {},
      description: { kind: 'mock:none', source: 'none', stagedFiles: [], refreshWriteback: 'atomic-file-replace' },
      install: async () => {}, writeBack: async () => 'unchanged',
      dispose: () => rm(root, { recursive: true, force: true }),
    };
  }

  if (agent.adapter === 'codex') {
    const hostPath = join(homedir(), '.codex/auth.json');
    const auth = await readJson(hostPath);
    const directory = join(home, '.codex');
    await mkdir(directory, { recursive: true, mode: 0o700 });
    await writeFile(join(directory, 'auth.json'), `${JSON.stringify(auth, null, 2)}\n`, { mode: 0o600 });
    return {
      root, secretMaterial: [auth], environment: { CODEX_HOME: '/home/node/.codex' },
      description: { kind: 'codex:subscription', source: '~/.codex/auth.json', stagedFiles: ['.codex/auth.json'], refreshWriteback: 'atomic-file-replace' },
      install: (container) => install(root, container, '.codex'),
      writeBack: async (container) => {
        const path = join(root, 'refreshed.json');
        await copyFromContainer(container, '/home/node/.codex/auth.json', path);
        const refreshed = await readJson(path);
        if (equal(auth, refreshed)) return 'unchanged';
        if (!equal(await readJson(hostPath), auth)) throw new Error('Host Codex credential changed concurrently');
        await replaceJson(hostPath, refreshed);
        return 'updated';
      },
      dispose: () => rm(root, { recursive: true, force: true }),
    };
  }

  return stageKimi(root, home);
}

async function stageKimi(root: string, home: string): Promise<StagedAuthentication> {
  const hostPath = join(homedir(), '.kimi-code/credentials/kimi-code.json');
  const credential = await readJson(hostPath);
  const accessToken = credential.access_token;
  const refreshToken = credential.refresh_token;
  if (typeof accessToken !== 'string' || accessToken === '' || typeof refreshToken !== 'string' || refreshToken === '') {
    throw new Error('Kimi credential must contain non-empty access_token and refresh_token strings');
  }
  const kimi = join(home, '.kimi-code');
  await mkdir(join(kimi, 'credentials'), { recursive: true, mode: 0o700 });
  await writeFile(join(kimi, 'credentials/kimi-code.json'), `${JSON.stringify(credential, null, 2)}\n`, { mode: 0o600 });
  const deviceId = await readFile(join(homedir(), '.kimi-code/device_id'), 'utf8');
  await writeFile(join(kimi, 'device_id'), deviceId, { mode: 0o600 });
  await writeFile(join(kimi, 'config.toml'), kimiConfig(), { mode: 0o600 });
  return {
    root, secretMaterial: [accessToken, refreshToken, deviceId.trim()], environment: { KIMI_CODE_HOME: '/home/node/.kimi-code', KIMI_TELEMETRY_DISABLED: '1' },
    description: { kind: 'kimi-code:oauth', source: '~/.kimi-code/credentials/kimi-code.json', stagedFiles: ['.kimi-code/credentials/kimi-code.json', '.kimi-code/device_id', '.kimi-code/config.toml'], refreshWriteback: 'atomic-file-replace' },
    install: (container) => install(root, container, '.kimi-code'),
    writeBack: async (container) => {
      const path = join(root, 'refreshed.json');
      await copyFromContainer(container, '/home/node/.kimi-code/credentials/kimi-code.json', path);
      const refreshed = await readJson(path);
      if (equal(credential, refreshed)) return 'unchanged';
      if (!equal(await readJson(hostPath), credential)) throw new Error('Host Kimi credential changed concurrently');
      await replaceJson(hostPath, refreshed);
      return 'updated';
    },
    dispose: () => rm(root, { recursive: true, force: true }),
  };
}

function kimiConfig(): string {
  return `default_model = "kimi-code/k3"\ndefault_permission_mode = "yolo"\ndefault_plan_mode = false\nhooks = []\nmerge_all_available_skills = false\ntelemetry = false\n\n[providers."managed:kimi-code"]\ntype = "kimi"\nbase_url = "https://api.kimi.com/coding/v1"\n\n[providers."managed:kimi-code".oauth]\nstorage = "file"\nkey = "oauth/kimi-code"\n\n[models."kimi-code/k3"]\nprovider = "managed:kimi-code"\nmodel = "k3"\nmax_context_size = 1048576\ncapabilities = ["thinking", "always_thinking", "image_in", "video_in", "tool_use"]\nsupport_efforts = ["low", "high", "max"]\ndefault_effort = "high"\n\n[thinking]\nenabled = true\neffort = "high"\nkeep = "all"\n\n[tools]\ndisabled = ["WebSearch", "FetchURL", "Skill", "mcp__*"]\n\n[loop_control]\nreserved_context_size = 50000\n\n[background]\nmax_running_tasks = 4\nkeep_alive_on_exit = false\n\n[subagent]\ntimeout_ms = 0\n`;
}
