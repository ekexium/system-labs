import { open, type FileHandle } from 'node:fs/promises';
import { spawn, type ChildProcessWithoutNullStreams } from 'node:child_process';

import type { AgentDefinition } from '../shared/types.js';
import { runCommand } from './subprocess.js';

export interface NetworkSummary {
  readonly networkCaptureComplete: boolean;
  readonly recordCount: number;
  readonly unexpectedEgress: boolean;
  readonly unexpectedDestinations: readonly string[];
  readonly captureError?: string | undefined;
}

interface NetworkRecord {
  readonly timestamp: string;
  readonly kind: 'dns' | 'connect' | 'tls_client_hello';
  readonly destinationIp?: string | undefined;
  readonly destinationPort?: number | undefined;
  readonly dnsName?: string | undefined;
  readonly dnsAnswers?: readonly string[] | undefined;
  readonly tlsSni?: string | undefined;
  readonly expectedProviderDestination: boolean;
  readonly unexpectedEgress: boolean;
}

const EXPECTED_SUFFIXES: Readonly<Record<AgentDefinition['adapter'], readonly string[]>> = {
  pi: [],
  codex: ['openai.com', 'chatgpt.com', 'oaiusercontent.com'],
  'kimi-normal': ['kimi.com', 'moonshot.cn'],
  'kimi-swarm': ['kimi.com', 'moonshot.cn'],
  maka: [],
  prime: [],
  omp: [],
  grok: ['x.ai', 'grok.com'],
  mock: [],
};

export function providerSuffixes(agent: AgentDefinition): readonly string[] {
  if (agent.adapter === 'pi') {
    if (agent.model.startsWith('deepseek/')) return ['deepseek.com'];
    if (agent.model.startsWith('openai-codex/')) return ['openai.com', 'chatgpt.com'];
    if (agent.model.startsWith('openrouter/')) return ['openrouter.ai'];
  }
  if (agent.adapter === 'maka') {
    if (agent.model.startsWith('openai-codex/')) return ['openai.com', 'chatgpt.com', 'oaiusercontent.com'];
    if (agent.model.startsWith('deepseek/')) return ['deepseek.com'];
    if (agent.model.startsWith('kimi-coding-plan/')) return ['kimi.com', 'moonshot.cn'];
    throw new Error(`Unknown Maka provider for network classification: ${agent.model}`);
  }
  if (agent.adapter === 'prime') {
    if (agent.model.startsWith('openai-codex/')) return ['openai.com', 'chatgpt.com', 'oaiusercontent.com'];
    throw new Error(`Unknown Prime provider for network classification: ${agent.model}`);
  }
  if (agent.adapter === 'omp') {
    if (agent.model.startsWith('openai-codex/')) return ['openai.com', 'chatgpt.com', 'oaiusercontent.com'];
    throw new Error(`Unknown OMP provider for network classification: ${agent.model}`);
  }
  if (agent.adapter === 'grok') {
    if (agent.connectionSlug === 'official') return ['x.ai', 'grok.com'];
    if (agent.connectionSlug === 'packycode') return ['api.fan'];
    throw new Error(`Unknown Grok connection for network classification: ${String(agent.connectionSlug)}`);
  }
  return EXPECTED_SUFFIXES[agent.adapter];
}

function expectedName(name: string | undefined, suffixes: readonly string[]): boolean {
  if (name === undefined || name === '') return false;
  const lower = name.toLowerCase().replace(/\.$/, '');
  return suffixes.some((suffix) => lower === suffix || lower.endsWith(`.${suffix}`));
}

function splitAnswers(value: string): string[] {
  return value.split(',').map((item) => item.trim()).filter((item) => item !== '');
}

const TSHARK_FIELDS = [
  'frame.time_epoch', 'ip.dst', 'ipv6.dst', 'tcp.dstport', 'udp.dstport',
  'dns.qry.name', 'dns.a', 'dns.aaaa', 'dns.flags.response', 'tls.handshake.extensions_server_name',
] as const;

export function tsharkFieldsCommand(): string {
  return `echo $$ >/run/tikv-network-capture.pid; exec tshark -i any -n -l -Y 'dns || (tcp.flags.syn == 1 && tcp.flags.ack == 0) || tls.handshake.type == 1' -T fields -E separator=/t -E occurrence=a ${TSHARK_FIELDS.map((field) => `-e ${field}`).join(' ')}`;
}

export function splitTsharkFields(line: string): string[] {
  const columns = line.split('\t');
  if (columns.length !== TSHARK_FIELDS.length) {
    throw new Error(`tshark emitted ${columns.length} fields, expected ${TSHARK_FIELDS.length}`);
  }
  return columns;
}

export class NetworkCapture {
  private process: ChildProcessWithoutNullStreams | undefined;
  private output: FileHandle | undefined;
  private readonly expectedIps = new Set<string>();
  private readonly unexpected = new Set<string>();
  private readonly pendingConnections: Array<{ timestamp: string; destinationIp?: string | undefined; destinationPort?: number | undefined }> = [];
  private readonly suffixes: readonly string[];
  private pending = '';
  private consumeChain: Promise<void> = Promise.resolve();
  private records = 0;
  private parseError: string | undefined;
  private exitCode: number | null = null;
  private stderr = '';

  constructor(
    private readonly container: string,
    agent: AgentDefinition,
    private readonly outputPath: string,
  ) {
    this.suffixes = providerSuffixes(agent);
  }

  async start(): Promise<void> {
    this.output = await open(this.outputPath, 'wx', 0o600);
    const args = ['exec', '--user', 'root', this.container, 'sh', '-c',
      tsharkFieldsCommand()];
    const capture = spawn('docker', args, { stdio: ['pipe', 'pipe', 'pipe'] });
    capture.stdin.end();
    this.process = capture;
    capture.stdout.setEncoding('utf8');
    capture.stderr.setEncoding('utf8');
    capture.stdout.on('data', (chunk: string) => {
      this.consumeChain = this.consumeChain.then(() => this.consume(chunk)).catch((error: unknown) => {
        this.parseError ??= error instanceof Error ? error.message : String(error);
      });
    });
    capture.stderr.on('data', (chunk: string) => { this.stderr += chunk; });
    capture.on('close', (code) => { this.exitCode = code; });
    await new Promise((resolve) => setTimeout(resolve, 750));
    if (capture.exitCode !== null) throw new Error(`tshark exited during startup: ${this.stderr.trim()}`);
  }

  private async consume(chunk: string): Promise<void> {
    this.pending += chunk;
    while (true) {
      const newline = this.pending.indexOf('\n');
      if (newline < 0) return;
      const line = this.pending.slice(0, newline).replace(/\r$/, '');
      this.pending = this.pending.slice(newline + 1);
      if (line !== '') {
        try { await this.consumeLine(line); }
        catch (error) { this.parseError ??= error instanceof Error ? error.message : String(error); }
      }
    }
  }

  private async consumeLine(line: string): Promise<void> {
    const columns = splitTsharkFields(line);
    const [epoch = '', ipv4 = '', ipv6 = '', tcpPort = '', udpPort = '', dnsName = '', a = '', aaaa = '', response = '', sni = ''] = columns;
    const destinationIp = ipv4 || ipv6 || undefined;
    const portText = tcpPort || udpPort;
    const destinationPort = portText === '' ? undefined : Number.parseInt(portText, 10);
    const answers = [...splitAnswers(a), ...splitAnswers(aaaa)];
    const isDns = dnsName !== '' || answers.length > 0;
    let kind: NetworkRecord['kind'] = isDns ? 'dns' : sni !== '' ? 'tls_client_hello' : 'connect';
    let expected = false;
    if (isDns) {
      expected = expectedName(dnsName, this.suffixes);
      if (response === '1' && expected) for (const answer of answers) this.expectedIps.add(answer);
    } else {
      expected = expectedName(sni || undefined, this.suffixes) || (destinationIp !== undefined && this.expectedIps.has(destinationIp));
    }
    const timestamp = epoch === '' ? new Date().toISOString() : new Date(Number.parseFloat(epoch) * 1000).toISOString();
    if (kind === 'tls_client_hello' && expected && destinationIp !== undefined) this.expectedIps.add(destinationIp);
    if (kind === 'connect') {
      this.pendingConnections.push({ timestamp, destinationIp, destinationPort });
      return;
    }
    const unexpected = !expected;
    if (unexpected) this.unexpected.add(dnsName || sni || `${destinationIp ?? 'unknown'}:${destinationPort ?? 0}`);
    const record: NetworkRecord = {
      timestamp, kind, destinationIp, destinationPort, dnsName: dnsName || undefined,
      dnsAnswers: answers.length === 0 ? undefined : answers, tlsSni: sni || undefined,
      expectedProviderDestination: expected, unexpectedEgress: unexpected,
    };
    await this.output?.write(`${JSON.stringify(record)}\n`);
    this.records += 1;
  }

  async stop(): Promise<NetworkSummary> {
    let stopError: string | undefined;
    try {
      await runCommand('docker', ['exec', '--user', 'root', this.container, 'sh', '-c',
        'test -r /run/tikv-network-capture.pid && kill -INT "$(cat /run/tikv-network-capture.pid)"'], { allowExitCodes: [1] });
    } catch (error) { stopError = error instanceof Error ? error.message : String(error); }
    if (this.process !== undefined && this.process.exitCode === null) {
      await Promise.race([
        new Promise<void>((resolve) => this.process?.once('close', () => resolve())),
        new Promise<void>((resolve) => setTimeout(resolve, 5000)),
      ]);
      if (this.process.exitCode === null) this.process.kill('SIGKILL');
    }
    await this.consumeChain;
    if (this.pending.trim() !== '') {
      try { await this.consumeLine(this.pending.trim()); }
      catch (error) { this.parseError ??= error instanceof Error ? error.message : String(error); }
    }
    for (const connection of this.pendingConnections) {
      const expected = connection.destinationIp !== undefined && this.expectedIps.has(connection.destinationIp);
      const unexpected = !expected;
      if (unexpected) this.unexpected.add(`${connection.destinationIp ?? 'unknown'}:${connection.destinationPort ?? 0}`);
      await this.output?.write(`${JSON.stringify({ ...connection, kind: 'connect', expectedProviderDestination: expected, unexpectedEgress: unexpected } satisfies NetworkRecord)}\n`);
      this.records += 1;
    }
    await this.output?.sync();
    await this.output?.close();
    const captureError = this.parseError ?? stopError ?? (this.exitCode !== 0 && this.exitCode !== 130 ? this.stderr.trim() || `tshark exit ${this.exitCode}` : undefined);
    return {
      networkCaptureComplete: captureError === undefined,
      recordCount: this.records,
      unexpectedEgress: this.unexpected.size > 0,
      unexpectedDestinations: [...this.unexpected].sort(),
      captureError,
    };
  }
}
