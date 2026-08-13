import { spawn, type ChildProcessWithoutNullStreams } from 'node:child_process';
import { createHash } from 'node:crypto';
import { open, readFile, type FileHandle } from 'node:fs/promises';
import { createInterface } from 'node:readline';

import type { AgentDefinition, TrialSelection } from '../shared/types.js';
import { normalizeRawEvent, parseWorkerEnvelope, type WorkerEnvelope } from './adapter-events.js';
import { ArtifactStore } from './artifact-store.js';
import { stageAuthentication } from './auth.js';
import {
  CONFORMANCE_MAIN_PROMPT,
  CONFORMANCE_GROK_SUBAGENT_PROMPT,
  CONFORMANCE_OMP_TASK_PROMPT,
  CONFORMANCE_POSTFLIGHT_PROMPT,
  CONFORMANCE_PRIME_RLM_PROMPT,
  CONFORMANCE_SWARM_PROMPT,
} from './conformance.js';
import {
  containerPid, createTrialContainer, inspectImage, killContainer, removeContainer,
  startContainer, stopContainer, workspacePatch,
} from './docker.js';
import { captureExperimentGitState } from './git-state.js';
import { NetworkCapture, type NetworkSummary } from './network-capture.js';
import { projectPath } from './paths.js';
import { SecretRedactor } from './redaction.js';
import { runCommand } from './subprocess.js';
import { IdleWatchdog, type WatchdogResult } from './watchdog.js';

const IDLE_TIMEOUT_MS = 30 * 60 * 1000;
const POSTFLIGHT_PATH = 'prompts/postflight.txt';

interface InvocationInput {
  readonly kind: 'trial' | 'conformance';
  readonly runId: string;
  readonly caseId: TrialSelection['caseId'];
  readonly promptId: string;
  readonly prompt: string;
  readonly promptSha256: string;
  readonly postflight: string;
  readonly agent: AgentDefinition;
  readonly thinking: string;
  readonly idleTimeoutMs?: number;
}

export interface InvocationResult {
  readonly runId: string;
  readonly artifactDirectory: string;
  readonly finalAnswer: string;
  readonly postflightAnswer: string;
  readonly network: NetworkSummary;
}

function sha256(value: string | Buffer): string { return createHash('sha256').update(value).digest('hex'); }
function safeContainerName(runId: string): string { return `tikv-19891-${runId.toLowerCase().replace(/[^a-z0-9_.-]/g, '-').slice(0, 80)}`; }

class WorkerClient {
  private readonly process: ChildProcessWithoutNullStreams;
  private readonly stdoutLog: FileHandle;
  private readonly rawEvents: FileHandle;
  private readonly events: FileHandle;
  private readonly waiters: Array<{ predicate: (event: WorkerEnvelope) => boolean; resolve: (event: WorkerEnvelope) => void; reject: (error: Error) => void }> = [];
  private readonly history: WorkerEnvelope[] = [];
  private chain: Promise<void> = Promise.resolve();
  private failure: Error | undefined;
  private closed = false;

  static async create(input: {
    readonly container: string; readonly config: unknown; readonly environment: Readonly<Record<string, string>>;
    readonly artifactDirectory: string; readonly redactor: SecretRedactor;
    readonly onActivity: (kind: string) => void; readonly onMainFinal: () => Promise<void>;
  }): Promise<WorkerClient> {
    const [stdoutLog, rawEvents, events] = await Promise.all([
      open(`${input.artifactDirectory}/stdout-stderr.log`, 'wx', 0o600),
      open(`${input.artifactDirectory}/raw-events.ndjson`, 'wx', 0o600),
      open(`${input.artifactDirectory}/events.ndjson`, 'wx', 0o600),
    ]);
    return new WorkerClient(input, stdoutLog, rawEvents, events);
  }

  private constructor(
    private readonly input: {
      readonly container: string; readonly config: unknown; readonly environment: Readonly<Record<string, string>>;
      readonly artifactDirectory: string; readonly redactor: SecretRedactor;
      readonly onActivity: (kind: string) => void; readonly onMainFinal: () => Promise<void>;
    }, stdoutLog: FileHandle, rawEvents: FileHandle, events: FileHandle,
  ) {
    this.stdoutLog = stdoutLog; this.rawEvents = rawEvents; this.events = events;
    const args = ['exec', '--user', 'node', '--interactive'];
    for (const [key, value] of Object.entries(input.environment)) args.push('--env', `${key}=${value}`);
    args.push('--env', `BENCH_WORKER_CONFIG=${JSON.stringify(input.config)}`, input.container,
      'node', '/opt/benchmark-worker/worker.mjs');
    this.process = spawn('docker', args, { stdio: ['pipe', 'pipe', 'pipe'] });
    const lines = createInterface({ input: this.process.stdout, crlfDelay: Infinity });
    lines.on('line', (line) => {
      this.input.onActivity('stdout');
      this.chain = this.chain.then(() => this.consumeLine(line)).catch((error: unknown) => this.fail(error));
    });
    this.process.stderr.setEncoding('utf8');
    this.process.stderr.on('data', (chunk: string) => {
      this.input.onActivity('stderr');
      this.chain = this.chain.then(() => this.stdoutLog.write(`${new Date().toISOString()} stderr ${this.input.redactor.redact(chunk)}`)).then(() => undefined).catch((error: unknown) => this.fail(error));
    });
    this.process.on('error', (error) => this.fail(error));
    this.process.on('close', (code, signal) => {
      this.closed = true;
      if ((code !== 0 || this.waiters.length > 0) && this.failure === undefined) this.fail(new Error(`Benchmark worker exited ${code ?? signal}`));
    });
  }

  private async consumeLine(line: string): Promise<void> {
    const redactedLine = this.input.redactor.redact(line);
    await this.stdoutLog.write(`${new Date().toISOString()} stdout ${redactedLine}\n`);
    const envelope = parseWorkerEnvelope(redactedLine);
    if (envelope.type === 'raw_event') {
      await this.rawEvents.write(`${JSON.stringify(envelope)}\n`);
      for (const event of normalizeRawEvent(envelope)) await this.events.write(`${JSON.stringify(event)}\n`);
    } else if (envelope.type === 'state' || envelope.type === 'usage' || envelope.type === 'final') {
      await this.events.write(`${JSON.stringify({ timestamp: envelope.timestamp, phase: envelope.phase, source: envelope.source ?? 'worker', type: envelope.type, data: envelope.data, text: envelope.text })}\n`);
    }
    if (envelope.type === 'final' && envelope.phase === 'main') await this.input.onMainFinal();
    if (envelope.type === 'error') {
      this.fail(new Error(envelope.message ?? 'Benchmark worker reported an error'));
      return;
    }
    this.history.push(envelope);
    const matching = this.waiters.filter((waiter) => waiter.predicate(envelope));
    for (const waiter of matching) waiter.resolve(envelope);
    for (const waiter of matching) this.waiters.splice(this.waiters.indexOf(waiter), 1);
  }

  private fail(error: unknown): void {
    if (this.failure !== undefined) return;
    this.failure = error instanceof Error ? error : new Error(String(error));
    for (const waiter of this.waiters.splice(0)) waiter.reject(this.failure);
  }

  waitFor(predicate: (event: WorkerEnvelope) => boolean): Promise<WorkerEnvelope> {
    if (this.failure !== undefined) return Promise.reject(this.failure);
    const existing = this.history.find(predicate);
    if (existing !== undefined) return Promise.resolve(existing);
    return new Promise((resolve, reject) => this.waiters.push({ predicate, resolve, reject }));
  }

  send(value: unknown): void {
    if (this.closed) throw new Error('Benchmark worker is closed');
    this.process.stdin.write(`${JSON.stringify(value)}\n`);
    this.input.onActivity('prompt_delivery');
  }

  async close(): Promise<void> {
    this.process.stdin.end();
    await this.chain;
    await Promise.all([this.stdoutLog.sync(), this.rawEvents.sync(), this.events.sync()]);
    await Promise.all([this.stdoutLog.close(), this.rawEvents.close(), this.events.close()]);
  }
}

export async function runTrial(selection: TrialSelection, runId: string): Promise<InvocationResult> {
  const postflight = await readFile(projectPath(POSTFLIGHT_PATH), 'utf8');
  return runInvocation({
    kind: 'trial', runId, caseId: selection.caseId, promptId: selection.promptId,
    prompt: selection.prompt, promptSha256: selection.promptSha256, postflight,
    agent: selection.agent, thinking: selection.thinking,
  });
}

export async function runConformance(input: {
  readonly runId: string; readonly caseId: TrialSelection['caseId'];
  readonly agent: AgentDefinition; readonly thinking: string;
  readonly idleTimeoutMs?: number;
}): Promise<InvocationResult> {
  const prompt = input.agent.adapter === 'kimi-swarm'
    ? CONFORMANCE_SWARM_PROMPT
    : input.agent.adapter === 'prime'
      ? CONFORMANCE_PRIME_RLM_PROMPT
      : input.agent.adapter === 'omp'
        ? CONFORMANCE_OMP_TASK_PROMPT
        : input.agent.adapter === 'grok'
          ? CONFORMANCE_GROK_SUBAGENT_PROMPT
          : CONFORMANCE_MAIN_PROMPT;
  const postflight = CONFORMANCE_POSTFLIGHT_PROMPT;
  return runInvocation({
    kind: 'conformance', runId: input.runId, caseId: input.caseId, promptId: 'conformance-v1',
    prompt, promptSha256: sha256(prompt), postflight, agent: input.agent, thinking: input.thinking,
    ...(input.idleTimeoutMs === undefined ? {} : { idleTimeoutMs: input.idleTimeoutMs }),
  });
}

async function runInvocation(input: InvocationInput): Promise<InvocationResult> {
  const store = new ArtifactStore(projectPath('artifacts'));
  const artifact = await store.create(input.runId);
  const tree = await captureExperimentGitState();
  const revision = tree.commit;
  const imageReference = `tikv-ai-review-19891:${input.caseId}-${revision}`;
  const image = await inspectImage(imageReference);
  const caseManifestPath = projectPath('cases', `${input.caseId}.corpus.json`);
  const caseManifestSha256 = sha256(await readFile(caseManifestPath));
  const container = safeContainerName(input.runId);
  const auth = await stageAuthentication(input.agent);
  const redactor = new SecretRedactor(auth.secretMaterial);
  const startedAt = new Date().toISOString();
  const manifest = {
    schemaVersion: 1, kind: input.kind, runId: input.runId, startedAt,
    testRevision: revision, testTree: tree, caseId: input.caseId, caseManifestSha256,
    promptId: input.promptId, promptSha256: input.promptSha256,
    postflightSha256: sha256(input.postflight),
    agent: input.agent, thinking: input.thinking, image, auth: auth.description,
    platform: 'linux/amd64', idleTimeoutMs: input.idleTimeoutMs ?? IDLE_TIMEOUT_MS,
  };
  await artifact.writeJsonExclusive('manifest.json', manifest);
  await artifact.writeTextExclusive('prompt.txt', input.prompt);

  let worker: WorkerClient | undefined;
  let watchdog: IdleWatchdog | undefined;
  let network: NetworkCapture | undefined;
  let networkSummary: NetworkSummary | undefined;
  let watchdogResult: WatchdogResult | undefined;
  let timeoutTriggered = false;
  let authWriteback: string = 'not-attempted';
  let patchWritten = false;
  let containerCreated = false;
  let finalAnswer = '';
  let postflightAnswer = '';
  let promptDeliveredAt: string | undefined;
  let finalAnswerEventAt: string | undefined;
  let finalAnswerFrozenAt: string | undefined;
  let postflightDeliveredAt: string | undefined;
  let failure: unknown;
  try {
    await createTrialContainer({ name: container, image: imageReference, runId: input.runId });
    containerCreated = true;
    await startContainer(container);
    await auth.install(container);
    const metadata = await runCommand('docker', ['exec', container, 'sh', '-c',
      "cat /opt/benchmark-metadata/tool-versions.tsv; printf '\\nkimi-sdk-source-commit\\t'; cat /opt/benchmark-metadata/kimi-sdk-source-commit.txt; printf 'kimi-sdk-pnpm-lock\\t'; cat /opt/benchmark-metadata/kimi-sdk-pnpm-lock.sha256; printf 'kimi-sdk-runtime-package-lock\\t'; cat /opt/benchmark-metadata/kimi-sdk-runtime-package-lock.sha256; printf 'maka-agent-source-commit\\t'; cat /opt/benchmark-metadata/maka-agent-source-commit.txt; printf 'maka-agent-package-lock\\t'; cat /opt/benchmark-metadata/maka-agent-package-lock.sha256; printf 'maka-agent-dist-manifest-sha256\\t'; sha256sum /opt/benchmark-metadata/maka-agent-dist.sha256 | cut -d' ' -f1; printf 'prime-agent-source-commit\\t'; cat /opt/benchmark-metadata/prime-agent-source-commit.txt; printf 'prime-agent-package-lock\\t'; cat /opt/benchmark-metadata/prime-agent-package-lock.sha256; printf 'prime-agent-dist-manifest-sha256\\t'; sha256sum /opt/benchmark-metadata/prime-agent-dist.sha256 | cut -d' ' -f1; printf 'prime-agent-python-lock\\t'; cat /opt/benchmark-metadata/prime-agent-python-lock.sha256; printf 'prime-agent-python-freeze-sha256\\t'; sha256sum /opt/benchmark-metadata/prime-agent-python-freeze.txt | cut -d' ' -f1; printf 'omp-source-commit\\t'; cat /opt/benchmark-metadata/omp-source-commit.txt; printf 'omp-package-lock\\t'; cat /opt/benchmark-metadata/omp-package-lock.sha256; printf 'omp-dist-manifest-sha256\\t'; sha256sum /opt/benchmark-metadata/omp-dist.sha256 | cut -d' ' -f1"]);
    const grokMetadata = await runCommand('docker', ['exec', container, 'sh', '-c',
      "printf 'grok-build-version\\t'; cat /opt/benchmark-metadata/grok-build-version.txt; printf 'grok-build-build-id\\t'; cat /opt/benchmark-metadata/grok-build-build-id.txt; printf 'grok-build-binary-sha256\\t'; cut -d' ' -f1 /opt/benchmark-metadata/grok-build-binary.sha256"]);
    await artifact.writeTextExclusive('image-tool-versions.txt', `${metadata.stdout}${grokMetadata.stdout}`);
    const pid = await containerPid(container);
    network = new NetworkCapture(container, input.agent, `${artifact.directory}/network.ndjson`);
    watchdog = new IdleWatchdog(pid, input.idleTimeoutMs ?? IDLE_TIMEOUT_MS, `${artifact.directory}/resource-samples.ndjson`, async () => {
      timeoutTriggered = true;
      await stopContainer(container, 60);
      await killContainer(container);
    });
    await watchdog.start();
    await network.start();
    worker = await WorkerClient.create({
      container, config: {
        adapter: input.agent.adapter, model: input.agent.model, thinking: input.thinking,
        ...(input.agent.connectionSlug === undefined ? {} : { connectionSlug: input.agent.connectionSlug }),
      },
      environment: auth.environment, artifactDirectory: artifact.directory, redactor,
      onActivity: (kind) => watchdog?.activity(kind),
      onMainFinal: async () => { if (networkSummary === undefined) networkSummary = await network?.stop(); },
    });
    await worker.waitFor((event) => event.type === 'ready');
    promptDeliveredAt = new Date().toISOString();
    worker.send({ type: 'run_main', prompt: input.prompt });
    const finalEvent = await worker.waitFor((event) => event.type === 'final' && event.phase === 'main');
    finalAnswerEventAt = finalEvent.timestamp;
    finalAnswer = redactor.redact(finalEvent.text ?? '');
    if (finalAnswer === '') throw new Error('Main final answer was empty');
    await artifact.writeTextExclusive('final-answer.txt', finalAnswer);
    finalAnswerFrozenAt = new Date().toISOString();
    while (networkSummary === undefined) await new Promise((resolve) => setTimeout(resolve, 10));
    await worker.waitFor((event) => event.type === 'state' && event.phase === 'main' && (event.data as { kind?: string } | undefined)?.kind === 'phase_done');
    postflightDeliveredAt = new Date().toISOString();
    worker.send({ type: 'run_postflight', prompt: input.postflight });
    const postflightEvent = await worker.waitFor((event) => event.type === 'final' && event.phase === 'postflight');
    postflightAnswer = redactor.redact(postflightEvent.text ?? '');
    await worker.waitFor((event) => event.type === 'state' && event.phase === 'postflight' && (event.data as { kind?: string } | undefined)?.kind === 'phase_done');
    await artifact.writeJsonExclusive('postflight.json', { prompt: input.postflight, answer: postflightAnswer, promptSha256: sha256(input.postflight) });
    worker.send({ type: 'close' });
    await worker.waitFor((event) => event.type === 'done');
    const patch = redactor.redact(await workspacePatch(container));
    await artifact.writeTextExclusive('workspace.patch', patch);
    patchWritten = true;
    authWriteback = await auth.writeBack(container);
  } catch (error) {
    failure = error;
  } finally {
    if (networkSummary === undefined && network !== undefined) {
      try { networkSummary = await network.stop(); } catch (error) {
        networkSummary = { networkCaptureComplete: false, recordCount: 0, unexpectedEgress: false, unexpectedDestinations: [], captureError: error instanceof Error ? error.message : String(error) };
      }
    }
    if (watchdog !== undefined) {
      try { watchdogResult = await watchdog.stop(); } catch {}
    }
    if (worker !== undefined) {
      try { await worker.close(); } catch (error) { failure ??= error; }
    }
    if (containerCreated && !patchWritten) {
      try {
        await artifact.writeTextExclusive('workspace.patch', redactor.redact(await workspacePatch(container)));
        patchWritten = true;
      } catch {}
    }
    if (containerCreated && authWriteback === 'not-attempted') {
      try { authWriteback = await auth.writeBack(container); } catch { authWriteback = 'failed'; }
    }
    if (containerCreated) {
      try { await removeContainer(container); } catch (error) { failure ??= error; }
    }
    await auth.dispose();
  }

  const completedAt = new Date().toISOString();
  const metrics = {
    startedAt, completedAt, durationMs: Date.parse(completedAt) - Date.parse(startedAt),
    status: failure === undefined ? 'completed' : timeoutTriggered ? 'infrastructure_timeout' : 'failed',
    timeoutTriggered, promptDeliveredAt, finalAnswerEventAt, finalAnswerFrozenAt, postflightDeliveredAt,
    watchdog: watchdogResult, network: networkSummary,
    authWriteback, error: failure === undefined ? undefined : redactor.redact(failure instanceof Error ? failure.stack ?? failure.message : String(failure)),
  };
  await artifact.writeJsonExclusive('metrics.json', metrics);
  if (failure !== undefined) throw failure;
  if (networkSummary === undefined) throw new Error('Network summary missing');
  return { runId: input.runId, artifactDirectory: artifact.directory, finalAnswer, postflightAnswer, network: networkSummary };
}
