import { open, type FileHandle } from 'node:fs/promises';

import { readResourceSnapshot, type ResourceSnapshot } from './docker.js';

export interface WatchdogResult {
  readonly idleTimeoutMs: number;
  readonly timedOut: boolean;
  readonly startedAt: string;
  readonly stoppedAt: string;
  readonly lastActivityAt: string;
  readonly resourceChangeCount: number;
  readonly explicitActivityCount: number;
  readonly sampleErrors: number;
}

export class IdleWatchdog {
  private timer: NodeJS.Timeout | undefined;
  private previous: ResourceSnapshot | undefined;
  private output: FileHandle | undefined;
  private lastActivity = Date.now();
  private readonly started = new Date();
  private timedOut = false;
  private stopping = false;
  private sampling = false;
  private resourceChanges = 0;
  private explicitActivities = 0;
  private sampleErrors = 0;
  private sampleNumber = 0;
  private recordChain: Promise<void> = Promise.resolve();

  constructor(
    private readonly pid: number,
    private readonly idleTimeoutMs: number,
    private readonly outputPath: string,
    private readonly onTimeout: () => Promise<void>,
  ) {}

  async start(): Promise<void> {
    this.output = await open(this.outputPath, 'wx', 0o600);
    this.previous = await readResourceSnapshot(this.pid);
    await this.record('start', this.previous);
    this.timer = setInterval(() => { void this.sample(); }, 5000);
    this.timer.unref();
  }

  activity(kind: string): void {
    this.lastActivity = Date.now();
    this.explicitActivities += 1;
    void this.record(`activity:${kind}`);
  }

  private async sample(): Promise<void> {
    if (this.sampling || this.stopping) return;
    this.sampling = true;
    try {
      const current = await readResourceSnapshot(this.pid);
      this.sampleNumber += 1;
      if (this.previous === undefined || current.cpu !== this.previous.cpu || current.io !== this.previous.io || current.network !== this.previous.network) {
        this.lastActivity = Date.now();
        this.resourceChanges += 1;
        await this.record('resource_change', current);
      } else if (this.sampleNumber % 12 === 0) {
        await this.record('heartbeat', current);
      }
      this.previous = current;
      if (!this.timedOut && Date.now() - this.lastActivity >= this.idleTimeoutMs) {
        this.timedOut = true;
        await this.record('idle_timeout', current);
        await this.onTimeout();
      }
    } catch (error) {
      this.sampleErrors += 1;
      await this.record('sample_error', undefined, error instanceof Error ? error.message : String(error));
    } finally {
      this.sampling = false;
    }
  }

  private record(kind: string, snapshot?: ResourceSnapshot, error?: string): Promise<void> {
    this.recordChain = this.recordChain.then(async () => {
      await this.output?.write(`${JSON.stringify({ timestamp: new Date().toISOString(), kind, snapshot, error })}\n`);
    });
    return this.recordChain;
  }

  async stop(): Promise<WatchdogResult> {
    this.stopping = true;
    if (this.timer !== undefined) clearInterval(this.timer);
    while (this.sampling) await new Promise((resolve) => setTimeout(resolve, 10));
    await this.record('stop', this.previous);
    await this.recordChain;
    await this.output?.sync();
    await this.output?.close();
    return {
      idleTimeoutMs: this.idleTimeoutMs,
      timedOut: this.timedOut,
      startedAt: this.started.toISOString(),
      stoppedAt: new Date().toISOString(),
      lastActivityAt: new Date(this.lastActivity).toISOString(),
      resourceChangeCount: this.resourceChanges,
      explicitActivityCount: this.explicitActivities,
      sampleErrors: this.sampleErrors,
    };
  }
}
