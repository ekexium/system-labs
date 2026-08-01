#!/usr/bin/env node

import { judgeRunArtifact } from './control/judge-artifacts.js';

const HELP = `Usage:
  bench run --case <case> --prompt <prompt> --agent <agent> --thinking <level>
  bench judge --run <run-id>

Atomic commands:
  run     Execute exactly one trial (implementation in progress)
  judge   Judge exactly one frozen final answer
`;

function flagValue(args: readonly string[], name: string): string {
  const index = args.indexOf(name);
  if (index < 0 || index + 1 >= args.length) {
    throw new Error(`Missing required ${name}`);
  }
  const value = args[index + 1];
  if (value === undefined || value.startsWith('--')) {
    throw new Error(`Missing value for ${name}`);
  }
  return value;
}

async function main(): Promise<void> {
  const [command, ...args] = process.argv.slice(2);
  if (command === undefined || command === '--help' || command === '-h' || command === 'help') {
    process.stdout.write(HELP);
    return;
  }

  if (command === 'judge') {
    const result = await judgeRunArtifact(flagValue(args, '--run'));
    process.stdout.write(`${JSON.stringify(result)}\n`);
    return;
  }

  if (command === 'run') {
    throw new Error('bench run is not implemented yet; no trial was started');
  }

  throw new Error(`Unknown command: ${command}\n\n${HELP}`);
}

main().catch((error: unknown) => {
  process.stderr.write(`${error instanceof Error ? error.message : String(error)}\n`);
  process.exitCode = 1;
});
