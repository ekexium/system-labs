import { randomUUID } from 'node:crypto';
import { chmod, mkdir, mkdtemp, open, readFile, rename, rm, stat, writeFile } from 'node:fs/promises';
import { homedir, tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import type { AgentDefinition } from '../shared/types.js';
import { copyFromContainer, copyIntoContainer } from './docker.js';
import { runCommand } from './subprocess.js';

export interface StagedAuthentication {
  readonly root: string;
  readonly secretMaterial: readonly unknown[];
  readonly environment: Readonly<Record<string, string>>;
  readonly description: {
    readonly kind: string; readonly source: string; readonly stagedFiles: readonly string[];
    readonly refreshWriteback: 'provider-entry-merge' | 'atomic-file-replace' | 'none';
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
type AuthenticationDirectory = '.pi' | '.prime' | '.omp' | '.grok' | '.codex' | '.kimi-code' | '.config/Maka';

const delay = (ms: number): Promise<void> => new Promise((resolve) => setTimeout(resolve, ms));

async function withCredentialFileLock<T>(path: string, fn: () => Promise<T>): Promise<T> {
  const lockPath = `${path}.lock`;
  const deadline = Date.now() + 10_000;
  for (;;) {
    try {
      await mkdir(lockPath);
      break;
    } catch (error) {
      if ((error as { code?: string }).code !== 'EEXIST') throw error;
      if (Date.now() >= deadline) {
        throw new Error(`Maka credentials are locked by another process (${lockPath}); the harness never steals this lock`);
      }
      await delay(25);
    }
  }
  try { return await fn(); }
  finally { await rm(lockPath, { recursive: true, force: true }); }
}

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

const PI_OPENROUTER_OX_ALPHA_MODELS = {
  providers: {
    openrouter: {
      models: [
        {
          id: 'stealth/ox-alpha',
          name: 'Ox Alpha',
          api: 'openai-completions',
          baseUrl: 'https://openrouter.ai/api/v1',
          reasoning: true,
          input: ['text', 'image'],
          contextWindow: 1_048_576,
          maxTokens: 131_072,
          cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
          compat: { supportsDeveloperRole: false, thinkingFormat: 'openrouter' },
        },
      ],
    },
  },
} as const;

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
    const stagedFiles = ['.pi/agent/auth.json', '.pi/agent/settings.json'];
    if (agent.model === 'openrouter/stealth/ox-alpha') {
      if (provider !== 'openrouter') throw new Error(`Ox Alpha overlay requires provider openrouter, got ${provider}`);
      await writeFile(join(directory, 'models.json'), `${JSON.stringify(PI_OPENROUTER_OX_ALPHA_MODELS, null, 2)}\n`, { mode: 0o600 });
      stagedFiles.push('.pi/agent/models.json');
    }
    return {
      root, secretMaterial: [credential], environment: {},
      description: { kind: `pi:${provider}`, source: '~/.pi/agent/auth.json', stagedFiles, refreshWriteback: 'provider-entry-merge' },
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

  if (agent.adapter === 'prime') {
    const provider = agent.model.split('/', 1)[0];
    if (provider !== 'openai-codex') throw new Error(`Unsupported Prime provider: ${provider}`);
    const hostPath = join(homedir(), '.pi/agent/auth.json');
    const host = await readJson(hostPath);
    const credential = host[provider];
    if (credential === undefined) throw new Error(`Prime authentication for ${provider} is unavailable`);
    const directory = join(home, '.prime/agent');
    await mkdir(join(directory, 'sessions'), { recursive: true, mode: 0o700 });
    await writeFile(
      join(directory, 'auth.json'),
      `${JSON.stringify({ [provider]: credential }, null, 2)}\n`,
      { mode: 0o600 },
    );
    await writeFile(join(directory, 'settings.json'), `${JSON.stringify({
      enableBuiltinSkills: false,
      bundledSkills: { websearch: false },
      quietStartup: true,
    }, null, 2)}\n`, { mode: 0o600 });
    return {
      root,
      secretMaterial: [credential],
      environment: {
        PRIME_AGENT_CODING_AGENT_DIR: '/home/node/.prime/agent',
        PRIME_AGENT_SESSION_DIR: '/home/node/.prime/agent/sessions',
        PRIME_AGENT_KERNEL_PYTHON: '/opt/prime-kernel/bin/python',
        PRIME_AGENT_BUILD_ID: 'v0.7.0',
        PI_OFFLINE: '1',
        PI_SKIP_VERSION_CHECK: '1',
      },
      description: {
        kind: `prime:${provider}`,
        source: '~/.pi/agent/auth.json',
        stagedFiles: ['.prime/agent/auth.json', '.prime/agent/settings.json'],
        refreshWriteback: 'provider-entry-merge',
      },
      install: (container) => install(root, container, '.prime'),
      writeBack: async (container) => {
        const path = join(root, 'refreshed.json');
        await copyFromContainer(container, '/home/node/.prime/agent/auth.json', path);
        const refreshed = (await readJson(path))[provider];
        if (refreshed === undefined) throw new Error(`Refreshed Prime auth omitted ${provider}`);
        const current = await readJson(hostPath);
        if (equal(current[provider], refreshed)) return 'unchanged';
        if (!equal(current[provider], credential)) throw new Error(`Host Pi credential for ${provider} changed concurrently`);
        await replaceJson(hostPath, { ...current, [provider]: refreshed });
        return 'updated';
      },
      dispose: () => rm(root, { recursive: true, force: true }),
    };
  }

  if (agent.adapter === 'omp') return stageOmp(root, home, agent);

  if (agent.adapter === 'grok') {
    if (agent.connectionSlug === 'official') return stageOfficialGrok(root, home, agent);
    if (agent.connectionSlug === 'packycode') return stagePackycodeGrok(root, home, agent);
    throw new Error(`Unsupported Grok Build connection: ${String(agent.connectionSlug)}`);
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

  if (agent.adapter === 'maka') return stageMaka(root, home, agent);

  return stageKimi(root, home);
}

interface GrokRoute {
  readonly model: string;
  readonly baseUrl: string;
  readonly name: string;
  readonly apiBackend: string;
  readonly contextWindow: number;
  readonly apiKey: string;
}

function parseTomlString(value: string, label: string): string {
  const trimmed = value.trim();
  if (!/^"(?:[^"\\]|\\.)*"$/.test(trimmed)) throw new Error(`${label} must be a TOML basic string`);
  try { return JSON.parse(trimmed) as string; }
  catch { throw new Error(`${label} contains an invalid string escape`); }
}

function fixedGrokRoute(config: string, model: string): GrokRoute {
  if (model !== 'grok-4.6') throw new Error(`Unsupported Grok Build model route: ${model}`);
  const header = `[model."${model}"]`;
  const start = config.split('\n').findIndex((line) => line.trim() === header);
  if (start < 0) throw new Error(`Grok Build route ${model} is unavailable`);
  const values = new Map<string, string>();
  for (const line of config.split('\n').slice(start + 1)) {
    const trimmed = line.trim();
    if (trimmed.startsWith('[')) break;
    if (trimmed === '' || trimmed.startsWith('#')) continue;
    const match = /^([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.+)$/.exec(trimmed);
    if (match === null) throw new Error(`Unsupported Grok Build route syntax near ${trimmed.slice(0, 40)}`);
    const [, key, value] = match;
    if (key === undefined || value === undefined) throw new Error('Invalid Grok Build route entry');
    if (values.has(key)) throw new Error(`Duplicate Grok Build route key: ${key}`);
    values.set(key, value);
  }
  const required = (key: string): string => {
    const value = values.get(key);
    if (value === undefined) throw new Error(`Grok Build route ${model} omits ${key}`);
    return value;
  };
  const route: GrokRoute = {
    model: parseTomlString(required('model'), 'Grok model'),
    baseUrl: parseTomlString(required('base_url'), 'Grok base_url').replace(/\/$/, ''),
    name: parseTomlString(required('name'), 'Grok route name'),
    apiBackend: parseTomlString(required('api_backend'), 'Grok api_backend'),
    contextWindow: Number.parseInt(required('context_window'), 10),
    apiKey: parseTomlString(required('api_key'), 'Grok api_key'),
  };
  if (route.model !== model || route.baseUrl !== 'https://slb-v1.api.fan/v1' ||
      route.name !== 'PackyCode' || route.apiBackend !== 'responses' ||
      route.contextWindow !== 500_000 || route.apiKey === '') {
    throw new Error(`Grok Build route ${model} does not match the frozen PackyCode configuration`);
  }
  return route;
}

export interface OfficialGrokAuthEntry {
  readonly key: string;
  readonly entry: JsonObject;
  readonly accessToken: string;
  readonly refreshToken: string;
}

export async function mergeOfficialGrokHostAuth(
  hostPath: string,
  original: OfficialGrokAuthEntry,
  refreshedFile: JsonObject,
): Promise<'unchanged' | 'updated'> {
  const refreshed = selectOfficialGrokAuth(refreshedFile);
  if (refreshed.key !== original.key) throw new Error('Refreshed official Grok credential key changed');
  if (equal(original.entry, refreshed.entry)) return 'unchanged';
  return withCredentialFileLock(hostPath, async () => {
    const current = await readJson(hostPath);
    const currentSelected = selectOfficialGrokAuth(current);
    if (currentSelected.key !== original.key || !equal(currentSelected.entry, original.entry)) {
      throw new Error('Host official Grok credential changed concurrently');
    }
    await replaceJson(hostPath, { ...current, [original.key]: refreshed.entry });
    return 'updated' as const;
  });
}

export function selectOfficialGrokAuth(hostAuth: JsonObject): OfficialGrokAuthEntry {
  const matches = Object.entries(hostAuth).flatMap(([key, value]) => {
    if (!key.startsWith('https://auth.x.ai::')) return [];
    const entry = object(value, `Grok auth entry ${key}`);
    if (entry.auth_mode !== 'oidc') return [];
    const accessToken = entry.key;
    const refreshToken = entry.refresh_token;
    if (typeof accessToken !== 'string' || accessToken === '') return [];
    if (typeof refreshToken !== 'string' || refreshToken === '') return [];
    return [{ key, entry, accessToken, refreshToken }];
  });
  if (matches.length !== 1) {
    throw new Error(`Expected exactly one official xAI OIDC Grok credential, found ${matches.length}`);
  }
  return matches[0] as OfficialGrokAuthEntry;
}

const GROK_ENVIRONMENT = {
  GROK_HOME: '/home/node/.grok',
  GROK_DISABLE_AUTOUPDATER: '1',
  GROK_TELEMETRY_ENABLED: '0',
  GROK_TELEMETRY_TRACE_UPLOAD: '0',
  GROK_FEEDBACK_ENABLED: '0',
  GROK_CLAUDE_SKILLS_ENABLED: '0',
  GROK_CURSOR_SKILLS_ENABLED: '0',
} as const;

async function writeOfficialGrokHome(directory: string, agent: AgentDefinition, selected: OfficialGrokAuthEntry): Promise<void> {
  await mkdir(join(directory, 'sessions'), { recursive: true, mode: 0o700 });
  await mkdir(join(directory, 'skills'), { recursive: true, mode: 0o700 });
  await writeFile(
    join(directory, 'auth.json'),
    `${JSON.stringify({ [selected.key]: selected.entry }, null, 2)}\n`,
    { mode: 0o600 },
  );
  await writeFile(
    join(directory, 'config.toml'),
    `[models]\ndefault = ${JSON.stringify(agent.model)}\n\n[marketplace]\nofficial_marketplace_auto_installed = false\ndefault_skills_installs_purged = true\n`,
    { mode: 0o600 },
  );
}

async function stageOfficialGrok(
  root: string,
  home: string,
  agent: AgentDefinition,
): Promise<StagedAuthentication> {
  if (agent.model !== 'grok-4.6') throw new Error(`Unsupported official Grok model: ${agent.model}`);
  const hostPath = join(homedir(), '.grok/auth.json');
  const selected = selectOfficialGrokAuth(await readJson(hostPath));
  await writeOfficialGrokHome(join(home, '.grok'), agent, selected);
  return {
    root,
    secretMaterial: [selected.accessToken, selected.refreshToken],
    environment: GROK_ENVIRONMENT,
    description: {
      kind: 'grok-build:official-oidc',
      source: '~/.grok/auth.json:auth.x.ai',
      stagedFiles: ['.grok/auth.json', '.grok/config.toml'],
      refreshWriteback: 'provider-entry-merge',
    },
    install: (container) => install(root, container, '.grok'),
    writeBack: async (container) => {
      const path = join(root, 'refreshed-grok-auth.json');
      await copyFromContainer(container, '/home/node/.grok/auth.json', path);
      return mergeOfficialGrokHostAuth(hostPath, selected, await readJson(path));
    },
    dispose: () => rm(root, { recursive: true, force: true }),
  };
}

async function stagePackycodeGrok(
  root: string,
  home: string,
  agent: AgentDefinition,
): Promise<StagedAuthentication> {
  const hostPath = join(homedir(), '.grok/config.toml');
  const route = fixedGrokRoute(await readFile(hostPath, 'utf8'), agent.model);
  const directory = join(home, '.grok');
  await mkdir(join(directory, 'sessions'), { recursive: true, mode: 0o700 });
  const quote = (value: string): string => JSON.stringify(value);
  const controlledConfig = `[models]\ndefault = ${quote(agent.model)}\n\n[model]\n\n[model.${quote(agent.model)}]\nmodel = ${quote(route.model)}\nbase_url = ${quote(route.baseUrl)}\nname = ${quote(route.name)}\napi_backend = ${quote(route.apiBackend)}\ncontext_window = ${route.contextWindow}\napi_key = ${quote(route.apiKey)}\n`;
  await writeFile(join(directory, 'config.toml'), controlledConfig, { mode: 0o600 });
  return {
    root,
    secretMaterial: [route.apiKey],
    environment: GROK_ENVIRONMENT,
    description: {
      kind: 'grok-build:packycode-api-key',
      source: '~/.grok/config.toml:model.grok-4.6',
      stagedFiles: ['.grok/config.toml'],
      refreshWriteback: 'none',
    },
    install: (container) => install(root, container, '.grok'),
    writeBack: async () => 'unchanged',
    dispose: () => rm(root, { recursive: true, force: true }),
  };
}

interface OmpCredential {
  readonly id: number;
  readonly provider: string;
  readonly credential_type: string;
  readonly data: string;
  readonly disabled_cause: string | null;
  readonly identity_key: string | null;
  readonly created_at: number;
  readonly updated_at: number;
}

function sqlString(value: string): string {
  return `'${value.replaceAll("'", "''")}'`;
}

function readOmpCredential(database: DatabaseSync, provider: string): OmpCredential {
  const rows = database.prepare(`
    SELECT id, provider, credential_type, data, disabled_cause, identity_key, created_at, updated_at
    FROM auth_credentials
    WHERE provider = ? AND disabled_cause IS NULL
    ORDER BY id
  `).all(provider) as unknown as OmpCredential[];
  if (rows.length !== 1) {
    throw new Error(`OMP requires exactly one enabled ${provider} credential, found ${rows.length}`);
  }
  return rows[0] as OmpCredential;
}

function sameOmpCredential(left: OmpCredential, right: OmpCredential): boolean {
  return left.provider === right.provider &&
    left.credential_type === right.credential_type &&
    left.data === right.data &&
    left.disabled_cause === right.disabled_cause &&
    left.identity_key === right.identity_key;
}

async function stageOmp(
  root: string,
  home: string,
  agent: AgentDefinition,
): Promise<StagedAuthentication> {
  const separator = agent.model.indexOf('/');
  if (separator < 1 || separator === agent.model.length - 1) throw new Error(`Invalid OMP model: ${agent.model}`);
  const provider = agent.model.slice(0, separator);
  if (provider !== 'openai-codex') throw new Error(`Unsupported OMP provider: ${provider}`);
  const hostPath = join(homedir(), '.omp/agent/agent.db');
  const host = new DatabaseSync(hostPath, { readOnly: true, timeout: 10_000 });
  let credential: OmpCredential;
  const directory = join(home, '.omp/agent');
  const stagedPath = join(directory, 'agent.db');
  await mkdir(join(directory, 'sessions'), { recursive: true, mode: 0o700 });
  try {
    credential = readOmpCredential(host, provider);
    host.exec(`VACUUM INTO ${sqlString(stagedPath)}`);
  } finally {
    host.close();
  }
  const staged = new DatabaseSync(stagedPath, { timeout: 10_000 });
  try {
    staged.exec('BEGIN IMMEDIATE');
    staged.prepare('DELETE FROM auth_credentials WHERE id <> ?').run(credential.id);
    for (const table of [
      'auth_credential_blocks', 'auth_credential_refresh_leases', 'cache', 'model_perf',
      'model_usage', 'settings', 'usage_cost_history', 'usage_history',
    ]) staged.exec(`DELETE FROM ${table}`);
    staged.exec('COMMIT');
  } catch (error) {
    try { staged.exec('ROLLBACK'); } catch {}
    throw error;
  } finally {
    staged.close();
  }

  return {
    root,
    secretMaterial: parsedSecret(credential.data),
    environment: {
      PI_CODING_AGENT_DIR: '/home/node/.omp/agent',
      PI_CODING_AGENT_SESSION_DIR: '/home/node/.omp/agent/sessions',
      PI_OFFLINE: '1',
      PI_SKIP_VERSION_CHECK: '1',
    },
    description: {
      kind: `omp:${provider}`,
      source: '~/.omp/agent/agent.db',
      stagedFiles: ['.omp/agent/agent.db'],
      refreshWriteback: 'provider-entry-merge',
    },
    install: (container) => install(root, container, '.omp'),
    writeBack: async (container) => {
      const refreshedPath = join(root, 'refreshed.db');
      await copyFromContainer(container, '/home/node/.omp/agent/agent.db', refreshedPath);
      const refreshedDb = new DatabaseSync(refreshedPath, { readOnly: true, timeout: 10_000 });
      let refreshed: OmpCredential;
      try { refreshed = readOmpCredential(refreshedDb, provider); }
      finally { refreshedDb.close(); }
      if (sameOmpCredential(credential, refreshed)) return 'unchanged';

      const currentDb = new DatabaseSync(hostPath, { timeout: 10_000 });
      try {
        currentDb.exec('BEGIN IMMEDIATE');
        const current = readOmpCredential(currentDb, provider);
        if (!sameOmpCredential(current, credential)) {
          throw new Error(`Host OMP credential for ${provider} changed concurrently`);
        }
        currentDb.prepare(`
          UPDATE auth_credentials
          SET credential_type = ?, data = ?, disabled_cause = ?, identity_key = ?, updated_at = ?
          WHERE id = ?
        `).run(
          refreshed.credential_type, refreshed.data, refreshed.disabled_cause,
          refreshed.identity_key, refreshed.updated_at, current.id,
        );
        currentDb.exec('COMMIT');
      } catch (error) {
        try { currentDb.exec('ROLLBACK'); } catch {}
        throw error;
      } finally {
        currentDb.close();
      }
      return 'updated';
    },
    dispose: () => rm(root, { recursive: true, force: true }),
  };
}

function stringMap(value: unknown, label: string): Record<string, string> {
  const source = object(value, label);
  const result: Record<string, string> = {};
  for (const [key, item] of Object.entries(source)) {
    if (typeof item !== 'string') throw new Error(`${label}.${key} must be a string`);
    result[key] = item;
  }
  return result;
}

function makaCredentialKind(providerType: string): 'apiKey' | 'oauthToken' {
  if (providerType === 'openai-codex') return 'oauthToken';
  if (providerType === 'deepseek' || providerType === 'kimi-coding-plan') return 'apiKey';
  throw new Error(`Unsupported Maka credential provider: ${providerType}`);
}

function parsedSecret(value: string): unknown[] {
  try { return [value, JSON.parse(value) as unknown]; }
  catch { return [value]; }
}

async function stageMaka(
  root: string,
  home: string,
  agent: AgentDefinition,
): Promise<StagedAuthentication> {
  if (agent.connectionSlug === undefined || agent.connectionSlug === '') {
    throw new Error(`Maka agent ${agent.id} has no connectionSlug`);
  }
  const separator = agent.model.indexOf('/');
  if (separator < 1 || separator === agent.model.length - 1) throw new Error(`Invalid Maka model: ${agent.model}`);
  const expectedProvider = agent.model.slice(0, separator);
  const expectedModel = agent.model.slice(separator + 1);
  const configHome = process.env.XDG_CONFIG_HOME ?? join(homedir(), '.config');
  const hostWorkspace = join(configHome, 'Maka/workspaces/default');
  const connectionPath = join(hostWorkspace, 'llm-connections.json');
  const credentialPath = join(hostWorkspace, 'credentials.json');
  const connectionFile = await readJson(connectionPath);
  if (!Array.isArray(connectionFile.connections)) throw new Error('Maka llm-connections.json connections must be an array');
  const connection = connectionFile.connections
    .map((item, index) => object(item, `Maka connection ${index}`))
    .find((item) => item.slug === agent.connectionSlug);
  if (connection === undefined) throw new Error(`Maka connection ${agent.connectionSlug} is unavailable`);
  if (connection.providerType !== expectedProvider) {
    throw new Error(`Maka connection ${agent.connectionSlug} provider is ${String(connection.providerType)}, expected ${expectedProvider}`);
  }
  const enabledModelIds = connection.enabledModelIds;
  let availableModels: string[];
  if (enabledModelIds !== undefined) {
    if (!Array.isArray(enabledModelIds) || !enabledModelIds.every((item) => typeof item === 'string')) {
      throw new Error(`Maka connection ${agent.connectionSlug} enabledModelIds must be strings`);
    }
    availableModels = enabledModelIds;
  } else if (Array.isArray(connection.models)) {
    availableModels = connection.models.map((item, index) => {
      const id = object(item, `Maka connection model ${index}`).id;
      if (typeof id !== 'string') throw new Error(`Maka connection model ${index}.id must be a string`);
      return id;
    });
  } else {
    availableModels = typeof connection.defaultModel === 'string' ? [connection.defaultModel] : [];
  }
  if (!availableModels.includes(expectedModel)) {
    throw new Error(`Maka connection ${agent.connectionSlug} does not enable model ${expectedModel}`);
  }
  const credentialFile = await readJson(credentialPath);
  if (credentialFile.version !== 1) throw new Error(`Unsupported Maka credential schema version: ${String(credentialFile.version)}`);
  const values = stringMap(credentialFile.values, 'Maka credentials.values');
  const credentialKey = `${agent.connectionSlug}:${makaCredentialKind(expectedProvider)}`;
  const credential = values[credentialKey];
  if (credential === undefined || credential === '') throw new Error(`Maka credential ${credentialKey} is unavailable`);

  const stagedWorkspace = join(home, '.config/Maka/workspaces/default');
  await mkdir(stagedWorkspace, { recursive: true, mode: 0o700 });
  await writeFile(join(stagedWorkspace, 'llm-connections.json'), `${JSON.stringify({
    defaultSlug: agent.connectionSlug, connections: [connection],
  }, null, 2)}\n`, { mode: 0o600 });
  await writeFile(join(stagedWorkspace, 'credentials.json'), `${JSON.stringify({
    version: 1, values: { [credentialKey]: credential },
  }, null, 2)}\n`, { mode: 0o600 });

  return {
    root,
    secretMaterial: parsedSecret(credential),
    environment: {
      XDG_CONFIG_HOME: '/home/node/.config',
      MAKA_AGENT_ROOT: '/opt/maka-agent',
      MAKA_WORKSPACE_ROOT: '/home/node/.config/Maka/workspaces/default',
    },
    description: {
      kind: `maka:${expectedProvider}`,
      source: '$XDG_CONFIG_HOME/Maka/workspaces/default',
      stagedFiles: [
        '.config/Maka/workspaces/default/llm-connections.json',
        '.config/Maka/workspaces/default/credentials.json',
      ],
      refreshWriteback: 'provider-entry-merge',
    },
    install: (container) => install(root, container, '.config/Maka'),
    writeBack: async (container) => {
      const refreshedPath = join(root, 'refreshed.json');
      await copyFromContainer(container, '/home/node/.config/Maka/workspaces/default/credentials.json', refreshedPath);
      const refreshedFile = await readJson(refreshedPath);
      if (refreshedFile.version !== 1) throw new Error('Refreshed Maka credential schema is not version 1');
      const refreshed = stringMap(refreshedFile.values, 'refreshed Maka credentials.values')[credentialKey];
      if (refreshed === undefined || refreshed === '') throw new Error(`Refreshed Maka auth omitted ${credentialKey}`);
      if (refreshed === credential) return 'unchanged';
      return withCredentialFileLock(credentialPath, async () => {
        const current = await readJson(credentialPath);
        if (current.version !== 1) throw new Error('Host Maka credential schema changed concurrently');
        const currentValues = stringMap(current.values, 'host Maka credentials.values');
        if (currentValues[credentialKey] !== credential) {
          throw new Error(`Host Maka credential ${credentialKey} changed concurrently`);
        }
        await replaceJson(credentialPath, {
          ...current, values: { ...currentValues, [credentialKey]: refreshed },
        });
        return 'updated' as const;
      });
    },
    dispose: () => rm(root, { recursive: true, force: true }),
  };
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
