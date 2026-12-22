#!/usr/bin/env node
// Prettier for files that are new on this branch, never for files already on master: reformatting those
// would cause conflicts with the many open branches.
//   node scripts/format-new.mjs --check            fail if a new file is not formatted (CI)
//   node scripts/format-new.mjs --write            format the new files
//   node scripts/format-new.mjs --write <file>...  the same, for these files only (the edit hook)
// The comparison point is origin/master, or FORMAT_BASE when set (CI, on master itself).
import { execFileSync, spawnSync } from 'node:child_process';
import { createRequire } from 'node:module';
import { dirname, isAbsolute, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const FORMATTED = /\.(js|mjs|cjs|jsx|ts|tsx|mts|css)$/;
const FILES_PER_RUN = 50; // Windows limits how long one command can be
const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');

const git = (...args) =>
  execFileSync('git', ['-c', 'core.safecrlf=false', ...args], { cwd: root, encoding: 'utf8' })
    .split('\0')
    .filter(Boolean);

function newFiles() {
  const base = process.env.FORMAT_BASE || 'origin/master';
  // One fork point even when master and the branch were merged into each other several times
  const [fork] = git('merge-base', base, 'HEAD').map((line) => line.trim());
  const added = git('diff', '--name-only', '--diff-filter=A', '--no-renames', '-z', fork);
  const untracked = git('ls-files', '--others', '--exclude-standard', '-z');
  return [...new Set([...added, ...untracked])].filter((file) => FORMATTED.test(file));
}

function main() {
  const [mode, ...only] = process.argv.slice(2);
  if (mode !== '--check' && mode !== '--write') {
    console.error('Use --check or --write.');
    return 2;
  }
  const wanted = only.map((file) => relative(root, isAbsolute(file) ? file : resolve(file)).replaceAll('\\', '/'));
  let files;
  try {
    files = newFiles().filter((file) => !wanted.length || wanted.includes(file));
  } catch (err) {
    console.error(`Could not compare this branch with master: ${err.message.split('\n')[0]}`);
    return 2;
  }
  if (!files.length) {
    console.log('No new files to format.');
    return 0;
  }

  const prettier = join(
    dirname(createRequire(import.meta.url).resolve('prettier/package.json')),
    'bin',
    'prettier.cjs',
  );
  let status = 0;
  for (let i = 0; i < files.length; i += FILES_PER_RUN) {
    const batch = files.slice(i, i + FILES_PER_RUN);
    const run = spawnSync(process.execPath, [prettier, mode, ...batch], { cwd: root, stdio: 'inherit' });
    if (run.status !== 0) status = run.status ?? 1;
  }
  if (status && mode === '--check') console.error('Run: npm run format:new');
  return status;
}

process.exitCode = main();
