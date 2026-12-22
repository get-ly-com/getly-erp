// After Claude writes or edits a file, format it if it is new on this branch. Never blocks the edit: CI
// repeats the check, so a missing Prettier or a syntax error halfway through an edit is not a problem here.
import { spawnSync } from 'node:child_process';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..', '..');
let input = '';
for await (const chunk of process.stdin) input += chunk;

const file = JSON.parse(input || '{}').tool_input?.file_path;
if (file) {
  spawnSync(process.execPath, [join(root, 'scripts', 'format-new.mjs'), '--write', file], {
    cwd: root,
    stdio: 'ignore',
  });
}
