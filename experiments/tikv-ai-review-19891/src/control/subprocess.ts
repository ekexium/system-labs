import { execFile } from 'node:child_process';
import { promisify } from 'node:util';

const execFileAsync = promisify(execFile);

export interface CommandResult {
  readonly stdout: string;
  readonly stderr: string;
}

export async function runCommand(
  file: string,
  args: readonly string[],
  options: {
    readonly cwd?: string;
    readonly env?: NodeJS.ProcessEnv;
    readonly allowExitCodes?: readonly number[];
  } = {},
): Promise<CommandResult> {
  try {
    const result = await execFileAsync(file, args, {
      ...(options.cwd === undefined ? {} : { cwd: options.cwd }),
      ...(options.env === undefined ? {} : { env: options.env }),
      encoding: 'utf8',
      maxBuffer: 256 * 1024 * 1024,
    });
    return { stdout: result.stdout, stderr: result.stderr };
  } catch (error) {
    if (
      typeof error === 'object' &&
      error !== null &&
      'code' in error &&
      typeof error.code === 'number' &&
      options.allowExitCodes?.includes(error.code)
    ) {
      const record = error as { stdout?: string; stderr?: string };
      return {
        stdout: record.stdout ?? '',
        stderr: record.stderr ?? '',
      };
    }
    throw error;
  }
}
