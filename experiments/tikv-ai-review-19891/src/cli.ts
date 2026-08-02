#!/usr/bin/env node

import { createRunId } from './control/artifact-store.js';
import { AGENT_IDS, CASE_IDS, PROMPT_IDS, resolveTrialSelection, THINKING_LEVELS } from './control/benchmark.js';
import { judgeRunArtifact } from './control/judge-artifacts.js';
import { runTrial } from './control/trial-runner.js';
import type { AgentId, CaseId, PromptId, ThinkingLevel } from './shared/types.js';

const HELP = `Usage:
  bench run --case <case> --prompt <prompt> --agent <agent> --thinking <level>
  bench judge --run <run-id>

Atomic commands:
  run     Execute exactly one fresh-container trial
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
    const caseId = flagValue(args, '--case');
    const promptId = flagValue(args, '--prompt');
    const agentId = flagValue(args, '--agent');
    const thinking = flagValue(args, '--thinking');
    if (!(CASE_IDS as readonly string[]).includes(caseId)) throw new Error(`Unknown case: ${caseId}`);
    if (!(PROMPT_IDS as readonly string[]).includes(promptId)) throw new Error(`Unknown prompt: ${promptId}`);
    if (!(AGENT_IDS as readonly string[]).includes(agentId)) throw new Error(`Unknown agent: ${agentId}`);
    if (!(THINKING_LEVELS as readonly string[]).includes(thinking)) throw new Error(`Unknown thinking level: ${thinking}`);
    const selection = await resolveTrialSelection({
      caseId: caseId as CaseId, promptId: promptId as PromptId,
      agentId: agentId as AgentId, thinking: thinking as ThinkingLevel,
    });
    const result = await runTrial(selection, createRunId());
    process.stdout.write(`${JSON.stringify({ run_id: result.runId, artifact_directory: result.artifactDirectory })}\n`);
    return;
  }

  throw new Error(`Unknown command: ${command}\n\n${HELP}`);
}

main().catch((error: unknown) => {
  process.stderr.write(`${error instanceof Error ? error.message : String(error)}\n`);
  process.exitCode = 1;
});
