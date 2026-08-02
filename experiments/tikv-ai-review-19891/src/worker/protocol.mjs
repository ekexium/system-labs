import { spawn } from 'node:child_process';
import { createInterface } from 'node:readline';

export function emit(type, fields = {}) {
  process.stdout.write(`${JSON.stringify({ protocolVersion: 1, timestamp: new Date().toISOString(), type, ...fields })}\n`);
}

export function assistantText(message) {
  if (!message || message.role !== 'assistant' || !Array.isArray(message.content)) return undefined;
  const text = message.content.filter((block) => block?.type === 'text' && typeof block.text === 'string').map((block) => block.text).join('');
  return text === '' ? undefined : text;
}

export async function runJsonlProcess({ command, args, cwd, env, source, phase, onEvent }) {
  return new Promise((resolve, reject) => {
    const child = spawn(command, args, { cwd, env: { ...process.env, ...env }, stdio: ['ignore', 'pipe', 'pipe'] });
    let parseError;
    const lines = createInterface({ input: child.stdout, crlfDelay: Infinity });
    lines.on('line', (line) => {
      if (line.trim() === '') return;
      try {
        const event = JSON.parse(line);
        emit('raw_event', { phase, source, event });
        onEvent(event);
      } catch (error) {
        parseError ??= `Invalid ${source} JSONL: ${error instanceof Error ? error.message : String(error)}; line=${line.slice(0, 500)}`;
      }
    });
    child.stderr.setEncoding('utf8');
    child.stderr.on('data', (chunk) => process.stderr.write(`[${source}:${phase}] ${chunk}`));
    child.on('error', reject);
    child.on('close', (code, signal) => {
      if (parseError) return reject(new Error(parseError));
      if (code !== 0) return reject(new Error(`${command} exited ${code ?? signal}`));
      resolve();
    });
  });
}
