#!/usr/bin/env node
// Deploy the frontend, but only after the role access tests pass.
// PREVIEW IS THE DEFAULT (founder rule 2026-11-28): production stays on the known-good version and new work
// goes out as a preview link. Production changes only when the founder asks for that promotion.
//   node scripts/deploy.mjs                      run the tests, then deploy a PREVIEW (app.get-ly.com unchanged)
//   node scripts/deploy.mjs --check              run the tests only
//   node scripts/deploy.mjs --head               preview of committed code only (clean checkout of HEAD); use this
//                                                while other sessions have unfinished files in the folder
//   node scripts/deploy.mjs --head --production  promote to production; only when the founder asked for it
//
// Every deploy adds a line to <git dir>/getly-rollback-points.jsonl with the commit and deploy URL. A production
// deploy also tags daily/YYYY-MM-DD on the commit it shipped (the day's latest production version) and records
// which deployment was live before, with the command to put it back.
//
// The tests live in the database (migration 486). This asks for a fresh run through
// public.role_tests_gate(p_key) with the site's public key and the private ROLE_TESTS_KEY from
// frontend/.env.local: no database password or service key is needed on this machine. If any check fails, nothing is deployed.
import { execSync, spawnSync } from 'node:child_process';
import { appendFileSync, copyFileSync, mkdirSync, mkdtempSync, readFileSync, rmdirSync, rmSync, symlinkSync, unlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');

function env(name) {
  if (process.env[name]) return process.env[name];
  try {
    const line = readFileSync(join(root, 'frontend', '.env.local'), 'utf8').split(/\r?\n/).find((l) => l.startsWith(`${name}=`));
    return line ? line.slice(name.length + 1).replace(/^["']|["']$/g, '').trim() : '';
  } catch {
    return '';
  }
}

const production = process.argv.includes('--production') || process.argv.includes('--prod');
const gitDir = () => execSync('git rev-parse --path-format=absolute --git-common-dir', { cwd: root }).toString().trim();

// What app.get-ly.com serves right now, so a production deploy can always be undone
function liveProduction() {
  const r = spawnSync('vercel inspect https://app.erpjoy.com', { cwd: root, shell: true, encoding: 'utf8' });
  const out = `${r.stdout || ''}\n${r.stderr || ''}`;
  return { id: out.match(/\bdpl_[A-Za-z0-9]+/)?.[0] || null, url: out.match(/https:\/\/[a-z0-9-]+\.vercel\.app/)?.[0] || null };
}

// Production ships only what is on master: any other checkout would remove features other sessions have
// released. Returns the reason to stop, or null.
function notMaster() {
  try {
    execSync('git fetch -q origin master', { cwd: root, stdio: ['ignore', 'ignore', 'pipe'] });
    const [head, master] = ['HEAD', 'origin/master'].map((ref) => execSync(`git rev-parse ${ref}`, { cwd: root }).toString().trim());
    if (head !== master) return `this folder is at ${head.slice(0, 9)} but origin/master is ${master.slice(0, 9)}`;
    if (execSync('git status --porcelain', { cwd: root }).toString().trim()) return 'this folder has changed or untracked files';
    return null;
  } catch (err) {
    return `could not compare with origin/master (${err.message.split('\n')[0]})`;
  }
}

// Run vercel deploy (preview, or production with --production); returns the deployment URL it printed
function vercelDeploy(cwd) {
  const cmd = `vercel deploy${production ? ' --prod' : ''} --yes --archive=tgz`;
  const r = spawnSync(cmd, { cwd, shell: true, encoding: 'utf8', stdio: ['inherit', 'pipe', 'inherit'] });
  if (r.stdout) process.stdout.write(r.stdout);
  if (r.status !== 0) throw new Error(`vercel deploy exited with ${r.status}`);
  return (r.stdout || '').match(/https:\/\/[^\s"]+\.vercel\.app/g)?.pop() || null;
}

function recordRollbackPoint(commit, url, previous) {
  const day = new Date().toISOString().slice(0, 10);
  const entry = { at: new Date().toISOString(), day, target: production ? 'production' : 'preview', commit, url, previous_production: previous };
  try { appendFileSync(join(gitDir(), 'getly-rollback-points.jsonl'), `${JSON.stringify(entry)}\n`); } catch (err) { console.warn(`Could not write the rollback log: ${err.message}`); }
  // Only production moves the daily tag: it marks what was live that day. Previews are logged above only.
  if (commit && production) {
    try {
      execSync(`git tag -f -a daily/${day} ${commit} -m "${entry.target} deploy ${url || ''}"`, { cwd: root, stdio: 'ignore' });
      console.log(`Rollback point: tag daily/${day} -> ${commit} (push it with: git push origin daily/${day} --force)`);
    } catch (err) { console.warn(`Could not tag daily/${day}: ${err.message}`); }
  }
  if (production && previous?.id) {
    console.log(`Before this deploy production was ${previous.id}. To put it back, point app.get-ly.com, api.get-ly.com and multi-saas-frontend.vercel.app at that deployment again (vercel alias set ${previous.url || previous.id} <domain>).`);
  }
}

// Exit by setting the code, not process.exit(): on Windows, exiting right after fetch() can crash Node
async function main() {
  console.log(production
    ? 'Target: PRODUCTION (app.get-ly.com / api.get-ly.com will change). Only run this when the founder asked for it.'
    : 'Target: preview (production stays as it is). Add --production only when the founder asks to promote.');
  const stale = production && !process.argv.includes('--check') ? notMaster() : null;
  if (stale) {
    console.error(`Not deploying to production: ${stale}. Deploy from a clean checkout of origin/master.`);
    return 1;
  }

  const url = env('NEXT_PUBLIC_SUPABASE_URL');
  const key = env('NEXT_PUBLIC_SUPABASE_ANON_KEY');
  const gateKey = env('ROLE_TESTS_KEY'); // private deploy gate key (migration 943); never commit it
  if (!url || !key || !gateKey) {
    console.error('Role tests: NEXT_PUBLIC_SUPABASE_URL, NEXT_PUBLIC_SUPABASE_ANON_KEY and ROLE_TESTS_KEY are needed (frontend/.env.local). Not deploying.');
    return 1;
  }

  console.log('Role tests: running…');
  // The gate starts the suite as a background database job (migration 1142: the public key's 3s
  // statement limit is shorter than the suite) and answers {pending: true}; ask again until it's done.
  let result;
  try {
    const started = Date.now();
    for (;;) {
      const res = await fetch(`${url}/rest/v1/rpc/role_tests_gate`, {
        method: 'POST',
        headers: { apikey: key, Authorization: `Bearer ${key}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ p_key: gateKey })
      });
      result = await res.json();
      if (!res.ok) throw new Error(result?.message || `HTTP ${res.status}`);
      if (!result.pending) break;
      if (Date.now() - started > 180000) throw new Error('the test run did not finish within 3 minutes');
      await new Promise((r) => setTimeout(r, 4000));
    }
  } catch (err) {
    console.error(`Role tests: could not run (${err.message}). Not deploying.`);
    return 1;
  }

  if (!result.ok) {
    console.error(`Role tests FAILED: ${result.passed} passed, ${result.failed.length} failed:`);
    for (const f of result.failed) console.error(`  - ${f}`);
    console.error('Not deploying. Fix these first.');
    return 1;
  }
  console.log(`Role tests: all ${result.passed} passed${result.fresh ? '' : ' (run in the last minute)'}.`);

  // Report tests (migration 1120): the six CEO reports must open for every company and their numbers must agree
  console.log('Report tests: running…');
  try {
    // Like the role tests, the suites run as a background database job (migration 1145); ask until done
    let rep;
    const started = Date.now();
    for (;;) {
      const res = await fetch(`${url}/rest/v1/rpc/report_tests_gate`, {
        method: 'POST',
        headers: { apikey: key, Authorization: `Bearer ${key}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ p_key: gateKey })
      });
      rep = await res.json();
      if (!res.ok) throw new Error(rep?.message || `HTTP ${res.status}`);
      if (!rep.pending) break;
      if (Date.now() - started > 240000) throw new Error('the report tests did not finish within 4 minutes');
      await new Promise((r) => setTimeout(r, 4000));
    }
    if (!rep.ok) {
      console.error(`Report tests FAILED: ${rep.passed} passed, ${rep.failed} failed:`);
      for (const f of rep.failures) console.error(`  - ${f.report}: ${f.check}${f.error ? ` (${f.error})` : ''}${f.company ? ` [company ${f.company}]` : ''}`);
      console.error('Not deploying. Fix these first.');
      return 1;
    }
    console.log(`Report and payroll tests: all ${rep.passed} passed across ${rep.companies} companies and ${rep.countries ?? 0} payroll countries.`);
    // Tax tables whose year has ended or ends soon (migration 1129): a reminder to load next year's figures, never a blocker
    const due = Array.isArray(rep.warnings) ? rep.warnings : [];
    if (due.length) {
      console.warn(`Tax tables to update: ${due.length}`);
      for (const w of due) console.warn(`  - ${w.country}: ${w.tax_year} ${w.state === 'pending' ? `next year loaded, still to confirm: ${w.pending}` : w.state === 'ended' ? `ended ${w.ends_on}` : w.state === 'no_end_date' ? 'has no end date' : `ends ${w.ends_on} (${w.days_left} days), next year not loaded`}`);
    }
  } catch (err) {
    console.error(`Report tests: could not run (${err.message}). Not deploying.`);
    return 1;
  }

  if (process.argv.includes('--check')) return 0;

  if (!process.argv.includes('--head')) {
    const previous = production ? liveProduction() : null;
    console.log(production ? 'Deploying the working folder to production…' : 'Deploying the working folder as a preview…');
    const url = vercelDeploy(root);
    // The working folder may hold uncommitted files, so tag HEAD but say so
    let commit = null;
    try { commit = execSync('git rev-parse --short HEAD', { cwd: root }).toString().trim(); } catch { /* not a git checkout */ }
    recordRollbackPoint(commit, url, previous);
    if (url) console.log(`${production ? 'Production' : 'Preview'} deployment: ${url}`);
    return 0;
  }

  // --head: deploy only what is committed, from a clean checkout of HEAD, so half-finished files that other
  // sessions have not committed yet can never break the production build.
  // One --head deploy at a time (each needs a full checkout and an upload): a second one waits, and if the
  // running one is already shipping this same commit there is nothing to do, since it carries everything committed.
  // In a git worktree .git is a file; the lock lives in the shared git folder so every checkout waits on the same one
  const lockFile = join(execSync('git rev-parse --path-format=absolute --git-common-dir', { cwd: root }).toString().trim(), 'getly-deploy.lock');
  const alive = (pid) => { try { process.kill(pid, 0); return true; } catch { return false; } };
  const readLock = () => { try { return JSON.parse(readFileSync(lockFile, 'utf8')); } catch { return null; } };
  const waitedSince = Date.now();
  for (;;) {
    const lock = readLock();
    if (!lock || !alive(lock.pid) || Date.now() - lock.started > 30 * 60000) break;
    const current = execSync('git rev-parse --short HEAD', { cwd: root }).toString().trim();
    if (lock.head === current) {
      console.log(`Another deploy is already shipping committed HEAD ${current}; nothing more to do.`);
      return 0;
    }
    if (Date.now() - waitedSince > 25 * 60000) { console.error('Waited 25 minutes for the other deploy. Not deploying; try again.'); return 1; }
    console.log(`Another deploy (${lock.head}) is running; waiting for it to finish…`);
    await new Promise((r) => setTimeout(r, 15000));
  }
  const head = execSync('git rev-parse --short HEAD', { cwd: root }).toString().trim();
  writeFileSync(lockFile, JSON.stringify({ pid: process.pid, head, started: Date.now() }));
  const dir = mkdtempSync(join(tmpdir(), 'getly-deploy-'));
  try {
    execSync(`git worktree add --detach "${dir}" HEAD`, { cwd: root, stdio: 'ignore' });
    mkdirSync(join(dir, '.vercel'), { recursive: true });
    copyFileSync(join(root, '.vercel', 'project.json'), join(dir, '.vercel', 'project.json'));
    // Type-check exactly what will ship, using the installed packages (a junction, nothing is copied).
    // Catches a committed file that imports something not committed, in a minute instead of a failed Vercel build.
    symlinkSync(join(root, 'node_modules'), join(dir, 'node_modules'), 'junction');
    console.log(`Type-checking committed HEAD ${head}…`);
    try {
      execSync(`"${join(root, 'node_modules', '.bin', 'tsc')}" --noEmit -p frontend --incremental false`, { cwd: dir, stdio: 'pipe' });
    } catch (err) {
      const out = String(err.stdout || '') + String(err.stderr || '');
      console.error(`Type check of committed code failed. Not deploying:\n${out.split('\n').filter((l) => l.includes('error TS')).slice(0, 15).join('\n')}`);
      return 1;
    }
    const previous = production ? liveProduction() : null;
    console.log(`Deploying committed HEAD ${head} ${production ? 'to production' : 'as a preview'}…`);
    const url = vercelDeploy(dir);
    recordRollbackPoint(head, url, previous);
    if (url) console.log(`${production ? 'Production' : 'Preview'} deployment: ${url}`);
  } finally {
    // Remove the node_modules junction itself first, so nothing below can ever reach the real packages
    try { rmdirSync(join(dir, 'node_modules')); } catch { /* not created */ }
    // Windows often keeps the folder locked for a moment after the upload: retry before giving up
    for (let attempt = 0; attempt < 5; attempt++) {
      try { execSync(`git worktree remove --force "${dir}"`, { cwd: root, stdio: 'ignore' }); break; } catch { /* try plain delete */ }
      try { rmSync(dir, { recursive: true, force: true }); try { execSync('git worktree prune', { cwd: root, stdio: 'ignore' }); } catch { /* ok */ } break; } catch { /* locked */ }
      await new Promise((r) => setTimeout(r, 3000));
    }
    try { if (readLock()?.pid === process.pid) unlinkSync(lockFile); } catch { /* already gone */ }
  }
  return 0;
}

process.exitCode = await main();
