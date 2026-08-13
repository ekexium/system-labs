#!/usr/bin/env node
import { readFile, writeFile } from 'node:fs/promises';

import { createRunId } from './control/artifact-store.js';
import { AGENTS, AGENT_IDS, CASE_IDS, THINKING_LEVELS } from './control/benchmark.js';
import {
  hasKimiSwarmEvidence,
  hasGrokConformanceEvidence,
  hasMakaConformanceEvidence,
  hasOmpConformanceEvidence,
  hasPrimeConformanceEvidence,
  isExactConformanceAnswer,
  type ConformanceEvent,
} from './control/conformance.js';
import { runConformance } from './control/trial-runner.js';
import type { AgentDefinition, AgentId, CaseId, ThinkingLevel } from './shared/types.js';

function value(args: readonly string[], flag: string): string {
  const index = args.indexOf(flag);
  const result = index < 0 ? undefined : args[index + 1];
  if (result === undefined || result.startsWith('--')) throw new Error(`Missing required ${flag}`);
  return result;
}

function rejectUnknownArguments(args: readonly string[]): void {
  const allowed = new Set(['--case', '--agent', '--thinking']);
  const seen = new Set<string>();
  for (let index = 0; index < args.length; index += 2) {
    const flag = args[index];
    if (flag === undefined || !allowed.has(flag)) throw new Error(`Unknown argument: ${flag ?? '<missing>'}`);
    if (seen.has(flag)) throw new Error(`Duplicate argument: ${flag}`);
    const argument = args[index + 1];
    if (argument === undefined || argument.startsWith('--')) throw new Error(`Missing required ${flag}`);
    seen.add(flag);
  }
}

async function main(): Promise<void> {
  const args = process.argv.slice(2);
  rejectUnknownArguments(args);
  const caseName = value(args, '--case');
  if (!(CASE_IDS as readonly string[]).includes(caseName)) throw new Error(`Unknown case: ${caseName}`);
  const agentName = value(args, '--agent');
  const thinking = value(args, '--thinking');
  if (!(THINKING_LEVELS as readonly string[]).includes(thinking)) throw new Error(`Unknown thinking: ${thinking}`);
  let agent: AgentDefinition;
  if (agentName === 'mock-agent') {
    if (thinking !== 'high') throw new Error('mock-agent supports only thinking=high');
    agent = { id: 'mock-agent', adapter: 'mock', model: 'mock/local', supportedThinking: ['high'] };
  } else {
    if (!(AGENT_IDS as readonly string[]).includes(agentName)) throw new Error(`Unknown agent: ${agentName}`);
    agent = AGENTS[agentName as AgentId];
    if (!agent.supportedThinking.includes(thinking as ThinkingLevel)) throw new Error(`${agentName} does not support thinking=${thinking}`);
  }
  const runId = `conformance-${createRunId()}`;
  const result = await runConformance({ runId, caseId: caseName as CaseId, agent, thinking });
  const events = (await readFile(`${result.artifactDirectory}/events.ndjson`, 'utf8')).trim().split('\n').filter(Boolean).map((line) => JSON.parse(line) as ConformanceEvent);
  const checks = {
    mainFinal: isExactConformanceAnswer(result.finalAnswer, 'CONFORMANCE_MAIN_OK'),
    postflight: isExactConformanceAnswer(result.postflightAnswer, 'CONFORMANCE_POSTFLIGHT_OK'),
    toolStart: events.some((event) => event.type === 'tool_start'),
    toolEnd: events.some((event) => event.type === 'tool_end'),
    usage: events.some((event) => event.type === 'usage'),
    swarmLifecycle: agent.adapter !== 'kimi-swarm' || hasKimiSwarmEvidence(events),
    makaConfiguration: agent.adapter !== 'maka' || hasMakaConformanceEvidence(events, {
      connectionSlug: agent.connectionSlug ?? '', model: agent.model, thinking,
    }),
    primeConfiguration: agent.adapter !== 'prime' || hasPrimeConformanceEvidence(events, {
      model: agent.model, thinking,
    }),
    ompConfiguration: agent.adapter !== 'omp' || hasOmpConformanceEvidence(events, {
      model: agent.model, thinking,
    }),
    grokConfiguration: agent.adapter !== 'grok' || hasGrokConformanceEvidence(events, {
      model: agent.model, thinking,
    }),
    networkCaptureComplete: result.network.networkCaptureComplete,
    cleanTermination: true,
  };
  const passed = Object.values(checks).every(Boolean);
  await writeFile(`${result.artifactDirectory}/conformance-result.json`, `${JSON.stringify({ passed, checks }, null, 2)}\n`, { flag: 'wx', mode: 0o600 });
  process.stdout.write(`${JSON.stringify({ run_id: runId, passed, checks })}\n`);
  if (!passed) process.exitCode = 1;
}

main().catch((error: unknown) => {
  process.stderr.write(`${error instanceof Error ? error.stack ?? error.message : String(error)}\n`);
  process.exitCode = 1;
});
