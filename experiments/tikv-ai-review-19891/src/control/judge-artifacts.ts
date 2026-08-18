import { readFile } from 'node:fs/promises';

import {
  createChildArtifactDirectory,
  type ArtifactRunDirectory,
  writeArtifactJson,
  writeArtifactText,
} from './artifact-store.js';
import { captureExperimentGitState } from './git-state.js';
import { invokeFixedJudge } from './judge.js';
import { projectPath } from './paths.js';

function assertRunId(runId: string): void {
  if (!/^[A-Za-z0-9][A-Za-z0-9._-]{0,199}$/.test(runId)) {
    throw new Error(`Invalid run_id: ${runId}`);
  }
}

export function assertJudgeableFrozenAnswer(input: {
  readonly runId: string;
  readonly kind?: string;
  readonly status?: string;
  readonly finalAnswer: string;
  readonly finalAnswerFrozenAt?: string;
}): { readonly sourceRunStatus: string; readonly judgedDespiteFailure: boolean } {
  if (input.kind !== 'trial') {
    throw new Error(`Run ${input.runId} is not a benchmark trial`);
  }
  if (input.finalAnswer.trim() === '' || typeof input.finalAnswerFrozenAt !== 'string' || input.finalAnswerFrozenAt === '') {
    throw new Error(`Run ${input.runId} has no frozen final answer`);
  }
  if (input.status === 'completed') {
    return { sourceRunStatus: input.status, judgedDespiteFailure: false };
  }
  if (input.status === 'failed') {
    return { sourceRunStatus: input.status, judgedDespiteFailure: true };
  }
  throw new Error(`Run ${input.runId} is not a completed benchmark trial`);
}

export async function judgeRunArtifact(runId: string): Promise<{
  readonly judgeRunId: string;
  readonly score: number;
  readonly success: boolean;
  readonly explanation: string;
}> {
  assertRunId(runId);
  const sourceRun: ArtifactRunDirectory = {
    runId,
    path: projectPath('artifacts', runId),
  };
  const [taskPrompt, finalAnswer, manifestText, metricsText, gitState] = await Promise.all([
    readFile(projectPath('artifacts', runId, 'prompt.txt'), 'utf8'),
    readFile(projectPath('artifacts', runId, 'final-answer.txt'), 'utf8'),
    readFile(projectPath('artifacts', runId, 'manifest.json'), 'utf8'),
    readFile(projectPath('artifacts', runId, 'metrics.json'), 'utf8'),
    captureExperimentGitState(),
  ]);
  const manifest = JSON.parse(manifestText) as { kind?: string };
  const metrics = JSON.parse(metricsText) as { status?: string; finalAnswerFrozenAt?: string };
  const judgeable = assertJudgeableFrozenAnswer({
    runId,
    finalAnswer,
    ...(manifest.kind === undefined ? {} : { kind: manifest.kind }),
    ...(metrics.status === undefined ? {} : { status: metrics.status }),
    ...(metrics.finalAnswerFrozenAt === undefined ? {} : { finalAnswerFrozenAt: metrics.finalAnswerFrozenAt }),
  });

  const judgeRun = await createChildArtifactDirectory(sourceRun, 'judge');
  await writeArtifactJson(judgeRun, 'input.json', {
    sourceRunId: runId,
    sourceRunStatus: judgeable.sourceRunStatus,
    judgedDespiteFailure: judgeable.judgedDespiteFailure,
    taskPromptSha256: await sha256Text(taskPrompt),
    finalAnswerSha256: await sha256Text(finalAnswer),
  });
  await writeArtifactJson(judgeRun, 'control-git-state.json', {
    commit: gitState.commit,
    dirty: gitState.dirty,
    controlPath: gitState.controlPath,
    patchSha256: gitState.patchSha256,
    statusPorcelainV1: gitState.statusPorcelainV1,
    untrackedFiles: gitState.untrackedFiles,
  });
  await writeArtifactText(judgeRun, 'control-worktree.patch', gitState.patch);

  try {
    const invocation = await invokeFixedJudge({ taskPrompt, finalAnswer });
    await Promise.all([
      writeArtifactText(judgeRun, 'system-prompt.txt', invocation.systemPrompt),
      writeArtifactText(judgeRun, 'user-prompt.txt', invocation.userPrompt),
      writeArtifactText(judgeRun, 'raw-response.txt', invocation.rawOutput),
      writeArtifactText(
        judgeRun,
        'raw-events.ndjson',
        invocation.events.map((event) => JSON.stringify(event)).join('\n') + '\n',
      ),
      writeArtifactJson(judgeRun, 'invocation.json', {
        startedAt: invocation.startedAt,
        completedAt: invocation.completedAt,
        provider: invocation.provider,
        model: invocation.model,
        thinking: invocation.thinking,
        validationError: invocation.validationError ?? null,
      }),
    ]);

    if (invocation.output === undefined) {
      await writeArtifactJson(judgeRun, 'error.json', {
        kind: 'invalid_judge_output',
        message: invocation.validationError ?? 'Unknown Judge output validation error',
      });
      throw new Error(invocation.validationError ?? 'Judge output validation failed');
    }

    const result = {
      judgeRunId: judgeRun.runId,
      score: invocation.output.score,
      success: invocation.output.score >= 3,
      explanation: invocation.output.explanation,
    };
    await writeArtifactJson(judgeRun, 'result.json', result);
    return result;
  } catch (error) {
    // If the invocation failed before returning a response, retain a structured
    // error without overwriting any more-specific error already written above.
    try {
      await writeArtifactJson(judgeRun, 'invocation-error.json', {
        kind: 'judge_invocation_error',
        message: error instanceof Error ? error.message : String(error),
      });
    } catch {
      // An existing exclusive file is preferable to hiding the original error.
    }
    throw error;
  }
}

async function sha256Text(text: string): Promise<string> {
  const { createHash } = await import('node:crypto');
  return createHash('sha256').update(text, 'utf8').digest('hex');
}
