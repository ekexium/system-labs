import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const moduleDirectory = dirname(fileURLToPath(import.meta.url));

// Compiled modules live under dist/src/control. The tracked project files are
// three levels above that directory.
export const projectRoot = resolve(moduleDirectory, '../../..');

export function projectPath(...parts: readonly string[]): string {
  return resolve(projectRoot, ...parts);
}
