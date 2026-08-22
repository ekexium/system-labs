import assert from 'node:assert/strict';
import { chmod, mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import test from 'node:test';

import { stageAuthentication } from '../src/control/auth.js';
import type { AgentDefinition } from '../src/shared/types.js';

const PI_AGENT: AgentDefinition = {
  id: 'pi-deepseek-v4-flash',
  adapter: 'pi',
  model: 'deepseek/deepseek-v4-flash',
  supportedThinking: ['high', 'max'],
};

const PI_OX_ALPHA_AGENT: AgentDefinition = {
  id: 'pi-openrouter-ox-alpha',
  adapter: 'pi',
  model: 'openrouter/stealth/ox-alpha',
  supportedThinking: ['high'],
};

const KIMI_AGENT: AgentDefinition = {
  id: 'kimi-code-normal-k3',
  adapter: 'kimi-normal',
  model: 'kimi-code/k3',
  supportedThinking: ['high', 'max'],
};

const MAKA_AGENT: AgentDefinition = {
  id: 'maka-deepseek-v4-flash',
  adapter: 'maka',
  model: 'deepseek/deepseek-v4-flash',
  connectionSlug: 'deepseek',
  supportedThinking: ['high', 'max'],
};

const MAKA_GPT_AGENT: AgentDefinition = {
  id: 'maka-gpt-5.6-sol', adapter: 'maka', model: 'openai-codex/gpt-5.6-sol',
  connectionSlug: 'codex-subscription', supportedThinking: ['high'],
};

const MAKA_KIMI_AGENT: AgentDefinition = {
  id: 'maka-kimi-k3', adapter: 'maka', model: 'kimi-coding-plan/k3',
  connectionSlug: 'kimi-coding-plan', supportedThinking: ['max'],
};

const PRIME_AGENT: AgentDefinition = {
  id: 'prime-gpt-5.6-sol', adapter: 'prime', model: 'openai-codex/gpt-5.6-sol',
  supportedThinking: ['high'],
};

const OMP_AGENT: AgentDefinition = {
  id: 'omp-gpt-5.6-sol', adapter: 'omp', model: 'openai-codex/gpt-5.6-sol',
  supportedThinking: ['high'],
};

const GROK_AGENT: AgentDefinition = {
  id: 'grok-build-grok-4.6', adapter: 'grok', model: 'grok-4.6',
  connectionSlug: 'official', supportedThinking: ['high'],
};

function createOmpDatabase(path: string): void {
  const database = new DatabaseSync(path);
  try {
    database.exec(`
      CREATE TABLE auth_credentials (
        id INTEGER PRIMARY KEY AUTOINCREMENT, provider TEXT NOT NULL, credential_type TEXT NOT NULL,
        data TEXT NOT NULL, disabled_cause TEXT DEFAULT NULL, identity_key TEXT DEFAULT NULL,
        created_at INTEGER NOT NULL DEFAULT 0, updated_at INTEGER NOT NULL DEFAULT 0
      );
      CREATE TABLE auth_credential_blocks (credential_id INTEGER, provider_key TEXT, block_scope TEXT, blocked_until_ms INTEGER, updated_at INTEGER);
      CREATE TABLE auth_credential_refresh_leases (credential_id INTEGER, owner TEXT, expires_at_ms INTEGER, updated_at INTEGER);
      CREATE TABLE cache (key TEXT, value TEXT, expires_at INTEGER);
      CREATE TABLE model_perf (model_key TEXT, samples REAL, output_tokens REAL, gen_ms REAL, ttft_samples REAL, ttft_ms REAL, updated_at INTEGER);
      CREATE TABLE model_usage (model_key TEXT, last_used_at INTEGER);
      CREATE TABLE settings (key TEXT, value TEXT, updated_at INTEGER);
      CREATE TABLE usage_cost_history (id INTEGER, recorded_at INTEGER, provider TEXT, account_key TEXT, cost_usd REAL);
      CREATE TABLE usage_history (id INTEGER, recorded_at INTEGER, provider TEXT, account_key TEXT, limit_id TEXT, label TEXT);
    `);
    const insert = database.prepare(`
      INSERT INTO auth_credentials (provider, credential_type, data, disabled_cause, identity_key, created_at, updated_at)
      VALUES (?, ?, ?, ?, ?, ?, ?)
    `);
    insert.run('openai-codex', 'oauth', '{"access":"omp-access","refresh":"omp-refresh"}', null, 'active-account', 1, 1);
    insert.run('openai-codex', 'oauth', '{"access":"disabled"}', 'expired', 'disabled-account', 1, 1);
    insert.run('kimi-code', 'oauth', '{"access":"must-not-stage"}', null, 'kimi-account', 1, 1);
  } finally { database.close(); }
}

test('authentication install uses canonical provider homes and scopes permissions as node', async () => {
  const root = await mkdtemp(join(tmpdir(), 'tikv-19891-auth-test-'));
  const fakeHome = join(root, 'home');
  const fakeBin = join(root, 'bin');
  const dockerLog = join(root, 'docker-args.log');
  const originalHome = process.env.HOME;
  const originalPath = process.env.PATH;
  const originalLog = process.env.DOCKER_ARGS_LOG;
  const originalXdgConfigHome = process.env.XDG_CONFIG_HOME;
  const originalRefreshedFile = process.env.REFRESHED_FILE;

  try {
    await mkdir(join(fakeHome, '.pi/agent'), { recursive: true });
    await mkdir(join(fakeHome, '.omp/agent'), { recursive: true });
    await mkdir(join(fakeHome, '.grok'), { recursive: true });
    await mkdir(join(fakeHome, '.kimi-code/credentials'), { recursive: true });
    await mkdir(join(fakeHome, '.config/Maka/workspaces/default'), { recursive: true });
    await mkdir(fakeBin);
    await writeFile(join(fakeHome, '.pi/agent/auth.json'), JSON.stringify({
      deepseek: { key: 'secret' },
      'openai-codex': { type: 'oauth', access: 'prime-access', refresh: 'prime-refresh' },
      openrouter: { type: 'oauth', access: 'or-access', refresh: 'or-refresh', expires: 1 },
    }));
    createOmpDatabase(join(fakeHome, '.omp/agent/agent.db'));
    await writeFile(join(fakeHome, '.grok/auth.json'), JSON.stringify({
      'https://auth.x.ai::test-client': {
        key: 'grok-oidc-access',
        auth_mode: 'oidc',
        refresh_token: 'grok-oidc-refresh',
        oidc_issuer: 'https://auth.x.ai',
        oidc_client_id: 'test-client',
      },
      'https://other.example::ignored': {
        key: 'must-not-stage',
        auth_mode: 'oidc',
        refresh_token: 'ignored-refresh',
      },
    }));
    await writeFile(join(fakeHome, '.kimi-code/credentials/kimi-code.json'), '{"access_token":"secret-token","refresh_token":"refresh-token","scope":"kimi-code"}\n');
    await writeFile(join(fakeHome, '.kimi-code/device_id'), 'test-device-id\n');
    await writeFile(join(fakeHome, '.config/Maka/workspaces/default/llm-connections.json'), JSON.stringify({
      defaultSlug: 'unrelated',
      connections: [
        { slug: 'deepseek', providerType: 'deepseek', defaultModel: 'deepseek-v4-flash', title: 'DeepSeek' },
        { slug: 'codex-subscription', providerType: 'openai-codex', defaultModel: 'gpt-5.6-sol' },
        { slug: 'kimi-coding-plan', providerType: 'kimi-coding-plan', defaultModel: 'k3-256k', enabledModelIds: ['k3-256k', 'k3'] },
        { slug: 'unrelated', providerType: 'openai', defaultModel: 'gpt-4o' },
      ],
    }));
    await writeFile(join(fakeHome, '.config/Maka/workspaces/default/credentials.json'), JSON.stringify({
      version: 1, values: {
        'deepseek:apiKey': 'maka-secret',
        'codex-subscription:oauthToken': '{"access":"oauth-secret"}',
        'kimi-coding-plan:apiKey': 'kimi-maka-secret',
        'unrelated:apiKey': 'must-not-stage',
      },
    }));
    const fakeDocker = join(fakeBin, 'docker');
    await writeFile(
      fakeDocker,
      '#!/bin/sh\nprintf \'%s\\037\' "$@" >> "$DOCKER_ARGS_LOG"\nprintf \'\\n\' >> "$DOCKER_ARGS_LOG"\ncase "$1:$2" in cp:trial-container:*) /bin/cp "$REFRESHED_FILE" "$3";; esac\n',
    );
    await chmod(fakeDocker, 0o700);
    process.env.HOME = fakeHome;
    process.env.PATH = `${fakeBin}:${originalPath ?? ''}`;
    process.env.DOCKER_ARGS_LOG = dockerLog;
    process.env.XDG_CONFIG_HOME = join(fakeHome, '.config');

    const staged = await stageAuthentication(PI_AGENT);
    try {
      assert.deepEqual(staged.description.stagedFiles, ['.pi/agent/auth.json', '.pi/agent/settings.json']);
      const piAuth = JSON.parse(await readFile(join(staged.root, 'home/node/.pi/agent/auth.json'), 'utf8')) as Record<string, unknown>;
      assert.deepEqual(Object.keys(piAuth), ['deepseek']);
      await assert.rejects(readFile(join(staged.root, 'home/node/.pi/agent/models.json')));
      await staged.install('trial-container');
    } finally {
      await staged.dispose();
    }
    const stagedOx = await stageAuthentication(PI_OX_ALPHA_AGENT);
    try {
      assert.deepEqual(stagedOx.description.stagedFiles, [
        '.pi/agent/auth.json', '.pi/agent/settings.json', '.pi/agent/models.json',
      ]);
      const oxAuth = JSON.parse(await readFile(join(stagedOx.root, 'home/node/.pi/agent/auth.json'), 'utf8')) as Record<string, unknown>;
      assert.deepEqual(Object.keys(oxAuth), ['openrouter']);
      assert.equal(JSON.stringify(oxAuth).includes('secret'), false);
      const models = JSON.parse(await readFile(join(stagedOx.root, 'home/node/.pi/agent/models.json'), 'utf8')) as {
        providers: { openrouter: { models: Array<{ id: string }> } };
      };
      assert.deepEqual(Object.keys(models.providers), ['openrouter']);
      assert.deepEqual(models.providers.openrouter.models.map((model) => model.id), ['stealth/ox-alpha']);
    } finally {
      await stagedOx.dispose();
    }
    const stagedKimi = await stageAuthentication(KIMI_AGENT);
    assert.equal(stagedKimi.description.source, '~/.kimi-code/credentials/kimi-code.json');
    assert.equal(stagedKimi.secretMaterial.length, 3);
    assert.equal(JSON.stringify(stagedKimi.secretMaterial).includes('kimi-code'), false);
    try {
      await stagedKimi.install('trial-container');
    } finally {
      await stagedKimi.dispose();
    }
    const stagedPrime = await stageAuthentication(PRIME_AGENT);
    try {
      const primeAuthPath = join(stagedPrime.root, 'home/node/.prime/agent/auth.json');
      const primeAuth = JSON.parse(await readFile(primeAuthPath, 'utf8')) as Record<string, unknown>;
      assert.deepEqual(Object.keys(primeAuth), ['openai-codex']);
      assert.equal(JSON.stringify(primeAuth).includes('deepseek'), false);
      assert.deepEqual(stagedPrime.environment, {
        PRIME_AGENT_CODING_AGENT_DIR: '/home/node/.prime/agent',
        PRIME_AGENT_SESSION_DIR: '/home/node/.prime/agent/sessions',
        PRIME_AGENT_KERNEL_PYTHON: '/opt/prime-kernel/bin/python',
        PRIME_AGENT_BUILD_ID: 'v0.7.0',
        PI_OFFLINE: '1',
        PI_SKIP_VERSION_CHECK: '1',
      });
      await stagedPrime.install('trial-container');
      const refreshedFile = join(root, 'prime-refreshed.json');
      await writeFile(refreshedFile, JSON.stringify({
        'openai-codex': { type: 'oauth', access: 'prime-access-new', refresh: 'prime-refresh-new' },
      }));
      process.env.REFRESHED_FILE = refreshedFile;
      assert.equal(await stagedPrime.writeBack('trial-container'), 'updated');
      const merged = JSON.parse(await readFile(join(fakeHome, '.pi/agent/auth.json'), 'utf8')) as Record<string, unknown>;
      assert.deepEqual(merged.deepseek, { key: 'secret' });
      assert.deepEqual(merged['openai-codex'], {
        type: 'oauth', access: 'prime-access-new', refresh: 'prime-refresh-new',
      });
    } finally {
      await stagedPrime.dispose();
    }
    const stagedOmp = await stageAuthentication(OMP_AGENT);
    try {
      const stagedPath = join(stagedOmp.root, 'home/node/.omp/agent/agent.db');
      const stagedDb = new DatabaseSync(stagedPath, { readOnly: true });
      try {
        const rows = stagedDb.prepare('SELECT provider, data FROM auth_credentials').all()
          .map((row) => ({ ...row }));
        assert.deepEqual(rows, [{ provider: 'openai-codex', data: '{"access":"omp-access","refresh":"omp-refresh"}' }]);
      } finally { stagedDb.close(); }
      assert.deepEqual(stagedOmp.environment, {
        PI_CODING_AGENT_DIR: '/home/node/.omp/agent',
        PI_CODING_AGENT_SESSION_DIR: '/home/node/.omp/agent/sessions',
        PI_OFFLINE: '1',
        PI_SKIP_VERSION_CHECK: '1',
      });
      await stagedOmp.install('trial-container');
      const refreshedFile = join(root, 'omp-refreshed.db');
      const sourceDb = new DatabaseSync(stagedPath, { readOnly: true });
      try { sourceDb.exec(`VACUUM INTO '${refreshedFile.replaceAll("'", "''")}'`); }
      finally { sourceDb.close(); }
      const refreshedDb = new DatabaseSync(refreshedFile);
      try {
        refreshedDb.prepare('UPDATE auth_credentials SET data = ?, updated_at = ?').run(
          '{"access":"omp-access-new","refresh":"omp-refresh-new"}', 2,
        );
      } finally { refreshedDb.close(); }
      process.env.REFRESHED_FILE = refreshedFile;
      assert.equal(await stagedOmp.writeBack('trial-container'), 'updated');
      const hostDb = new DatabaseSync(join(fakeHome, '.omp/agent/agent.db'), { readOnly: true });
      try {
        const rows = hostDb.prepare('SELECT provider, data, disabled_cause FROM auth_credentials ORDER BY id').all()
          .map((row) => ({ ...row }));
        assert.deepEqual(rows, [
          { provider: 'openai-codex', data: '{"access":"omp-access-new","refresh":"omp-refresh-new"}', disabled_cause: null },
          { provider: 'openai-codex', data: '{"access":"disabled"}', disabled_cause: 'expired' },
          { provider: 'kimi-code', data: '{"access":"must-not-stage"}', disabled_cause: null },
        ]);
      } finally { hostDb.close(); }
    } finally {
      await stagedOmp.dispose();
    }
    const stagedGrok = await stageAuthentication(GROK_AGENT);
    try {
      const stagedAuthPath = join(stagedGrok.root, 'home/node/.grok/auth.json');
      const stagedAuth = JSON.parse(await readFile(stagedAuthPath, 'utf8')) as Record<string, unknown>;
      assert.deepEqual(Object.keys(stagedAuth), ['https://auth.x.ai::test-client']);
      assert.equal(JSON.stringify(stagedAuth).includes('must-not-stage'), false);
      assert.equal(stagedGrok.description.refreshWriteback, 'provider-entry-merge');
      assert.deepEqual(stagedGrok.environment, {
        GROK_HOME: '/home/node/.grok', GROK_DISABLE_AUTOUPDATER: '1',
        GROK_TELEMETRY_ENABLED: '0', GROK_TELEMETRY_TRACE_UPLOAD: '0', GROK_FEEDBACK_ENABLED: '0',
        GROK_CLAUDE_SKILLS_ENABLED: '0', GROK_CURSOR_SKILLS_ENABLED: '0',
      });
      const refreshedFile = join(root, 'grok-refreshed.json');
      await writeFile(refreshedFile, await readFile(stagedAuthPath));
      process.env.REFRESHED_FILE = refreshedFile;
      assert.equal(await stagedGrok.writeBack('trial-container'), 'unchanged');
    } finally {
      await stagedGrok.dispose();
    }
    const stagedMaka = await stageAuthentication(MAKA_AGENT);
    try {
      const workspace = join(stagedMaka.root, 'home/node/.config/Maka/workspaces/default');
      const stagedConnections = JSON.parse(await readFile(join(workspace, 'llm-connections.json'), 'utf8')) as {
        defaultSlug: string; connections: Array<{ slug: string }>;
      };
      const stagedCredentials = JSON.parse(await readFile(join(workspace, 'credentials.json'), 'utf8')) as {
        values: Record<string, string>;
      };
      assert.deepEqual(stagedConnections, {
        defaultSlug: 'deepseek',
        connections: [{ slug: 'deepseek', providerType: 'deepseek', defaultModel: 'deepseek-v4-flash', title: 'DeepSeek' }],
      });
      assert.deepEqual(stagedCredentials.values, { 'deepseek:apiKey': 'maka-secret' });
      assert.deepEqual(stagedMaka.environment, {
        XDG_CONFIG_HOME: '/home/node/.config',
        MAKA_AGENT_ROOT: '/opt/maka-agent',
        MAKA_WORKSPACE_ROOT: '/home/node/.config/Maka/workspaces/default',
      });
      await stagedMaka.install('trial-container');
      const refreshedFile = join(root, 'maka-refreshed.json');
      await writeFile(refreshedFile, JSON.stringify({
        version: 1, values: { 'deepseek:apiKey': 'maka-secret-refreshed' },
      }));
      process.env.REFRESHED_FILE = refreshedFile;
      const hostCredentialPath = join(fakeHome, '.config/Maka/workspaces/default/credentials.json');
      const hostLock = `${hostCredentialPath}.lock`;
      await mkdir(hostLock);
      const releaseLock = setTimeout(() => { void rm(hostLock, { recursive: true, force: true }); }, 75);
      assert.equal(await stagedMaka.writeBack('trial-container'), 'updated');
      clearTimeout(releaseLock);
      const merged = JSON.parse(await readFile(hostCredentialPath, 'utf8')) as { values: Record<string, string> };
      assert.equal(merged.values['deepseek:apiKey'], 'maka-secret-refreshed');
      assert.equal(merged.values['unrelated:apiKey'], 'must-not-stage');
    } finally {
      await stagedMaka.dispose();
    }
    for (const [agent, key] of [
      [MAKA_GPT_AGENT, 'codex-subscription:oauthToken'],
      [MAKA_KIMI_AGENT, 'kimi-coding-plan:apiKey'],
    ] as const) {
      const stagedProvider = await stageAuthentication(agent);
      try {
        const credentials = JSON.parse(await readFile(join(
          stagedProvider.root, 'home/node/.config/Maka/workspaces/default/credentials.json',
        ), 'utf8')) as { values: Record<string, string> };
        assert.deepEqual(Object.keys(credentials.values), [key]);
      } finally {
        await stagedProvider.dispose();
      }
    }

    const calls = (await readFile(dockerLog, 'utf8'))
      .trim()
      .split('\n')
      .map((line) => line.split('\x1f').filter(Boolean));
    assert.equal(calls.length, 19);
    assert.equal(calls[0]?.[0], 'cp');
    assert.deepEqual(calls[1], [
      'exec', '--user', 'node', 'trial-container',
      'find', '/home/node/.pi', '-type', 'd', '-exec', 'chmod', '700', '{}', '+',
    ]);
    assert.deepEqual(calls[2], [
      'exec', '--user', 'node', 'trial-container',
      'find', '/home/node/.pi', '-type', 'f', '-exec', 'chmod', '600', '{}', '+',
    ]);
    assert.equal(calls[3]?.[0], 'cp');
    assert.deepEqual(calls[4], [
      'exec', '--user', 'node', 'trial-container',
      'find', '/home/node/.kimi-code', '-type', 'd', '-exec', 'chmod', '700', '{}', '+',
    ]);
    assert.deepEqual(calls[5], [
      'exec', '--user', 'node', 'trial-container',
      'find', '/home/node/.kimi-code', '-type', 'f', '-exec', 'chmod', '600', '{}', '+',
    ]);
    assert.equal(calls[6]?.[0], 'cp');
    assert.deepEqual(calls[7], [
      'exec', '--user', 'node', 'trial-container',
      'find', '/home/node/.prime', '-type', 'd', '-exec', 'chmod', '700', '{}', '+',
    ]);
    assert.deepEqual(calls[8], [
      'exec', '--user', 'node', 'trial-container',
      'find', '/home/node/.prime', '-type', 'f', '-exec', 'chmod', '600', '{}', '+',
    ]);
    assert.equal(calls[9]?.[0], 'cp');
    assert.match(calls[9]?.[1] ?? '', /^trial-container:\/home\/node\/\.prime\//);
    assert.equal(calls[10]?.[0], 'cp');
    assert.deepEqual(calls[11], [
      'exec', '--user', 'node', 'trial-container',
      'find', '/home/node/.omp', '-type', 'd', '-exec', 'chmod', '700', '{}', '+',
    ]);
    assert.deepEqual(calls[12], [
      'exec', '--user', 'node', 'trial-container',
      'find', '/home/node/.omp', '-type', 'f', '-exec', 'chmod', '600', '{}', '+',
    ]);
    assert.equal(calls[13]?.[0], 'cp');
    assert.match(calls[13]?.[1] ?? '', /^trial-container:\/home\/node\/\.omp\//);
    assert.equal(calls[14]?.[0], 'cp');
    assert.match(calls[14]?.[1] ?? '', /^trial-container:\/home\/node\/\.grok\//);
    assert.equal(calls[15]?.[0], 'cp');
    assert.deepEqual(calls[16], [
      'exec', '--user', 'node', 'trial-container',
      'find', '/home/node/.config/Maka', '-type', 'd', '-exec', 'chmod', '700', '{}', '+',
    ]);
    assert.deepEqual(calls[17], [
      'exec', '--user', 'node', 'trial-container',
      'find', '/home/node/.config/Maka', '-type', 'f', '-exec', 'chmod', '600', '{}', '+',
    ]);
    assert.equal(calls[18]?.[0], 'cp');
    assert.match(calls[18]?.[1] ?? '', /^trial-container:\/home\/node\/\.config\/Maka\//);
  } finally {
    if (originalHome === undefined) delete process.env.HOME;
    else process.env.HOME = originalHome;
    if (originalPath === undefined) delete process.env.PATH;
    else process.env.PATH = originalPath;
    if (originalLog === undefined) delete process.env.DOCKER_ARGS_LOG;
    else process.env.DOCKER_ARGS_LOG = originalLog;
    if (originalXdgConfigHome === undefined) delete process.env.XDG_CONFIG_HOME;
    else process.env.XDG_CONFIG_HOME = originalXdgConfigHome;
    if (originalRefreshedFile === undefined) delete process.env.REFRESHED_FILE;
    else process.env.REFRESHED_FILE = originalRefreshedFile;
    await rm(root, { recursive: true, force: true });
  }
});
