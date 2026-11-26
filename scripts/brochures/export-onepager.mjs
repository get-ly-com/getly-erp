// Prints one-page brochures to PDF with headless Edge. Skips files already exported.
//   node scripts/brochures/export-onepager.mjs <dest> --country SA            all 1,339 trades for one country
//   node scripts/brochures/export-onepager.mjs <dest> --trade plumbing        one trade for all 214 countries
//   node scripts/brochures/export-onepager.mjs <dest> --country SA --trade plumbing
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import { execFile } from 'node:child_process';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, '../..');
const args = process.argv.slice(2);
const dest = path.resolve(args[0] || path.join(here, 'pdf-one'));
const opt = (k) => { const i = args.indexOf('--' + k); return i >= 0 ? args[i + 1] : null; };
const edge = 'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe';
const page = pathToFileURL(path.join(here, 'out-one', 'index.html')).href;

const screens = JSON.parse(fs.readFileSync(path.join(root, 'frontend/public/data/industry-screens.json'), 'utf8'));
const landing = JSON.parse(fs.readFileSync(path.join(root, 'frontend/public/data/landing-templates.json'), 'utf8'));
const codes = Object.keys(screens).filter((c) => landing[c]).sort();
const countries = fs.readFileSync(path.join(here, 'countries.txt'), 'utf8').trim().split(/\r?\n/).map((l) => l.split('|')[0]);
const cc = opt('country'), tr = opt('trade');
if (!cc && !tr) { console.error('Pass --country XX and/or --trade word. All 286,546 at once is not supported on purpose.'); process.exit(1); }
const cs = cc ? countries.filter((c) => c === cc.toUpperCase()) : countries;
const ts = tr ? codes.filter((c) => c.includes(tr)) : codes;
const jobs = [];
for (const c of cs) for (const t of ts) jobs.push({ url: `${page}?t=${t}&c=${c}`, pdf: path.join(dest, c, `${c}-${String(codes.indexOf(t) + 1).padStart(4, '0')}-${t.split('.').pop()}.pdf`) });
for (const c of cs) fs.mkdirSync(path.join(dest, c), { recursive: true });
const todo = jobs.filter((j) => !fs.existsSync(j.pdf) || fs.statSync(j.pdf).size < 60000);
console.log(`${jobs.length} pages, ${todo.length} to export -> ${dest}`);

let done = 0, next = 0; const failed = [];
const run = (job, profile) => new Promise((res) => execFile(edge, ['--headless', '--disable-gpu', '--no-pdf-header-footer', '--virtual-time-budget=7000', `--user-data-dir=${profile}`, `--print-to-pdf=${job.pdf}`, job.url], { timeout: 90000 }, () => {
  if (!(fs.existsSync(job.pdf) && fs.statSync(job.pdf).size >= 60000)) failed.push(job.url);
  if (++done % 50 === 0 || done === todo.length) console.log(`${done}/${todo.length} done, ${failed.length} failed`);
  res();
}));
await Promise.all(Array.from({ length: 5 }, async (_, w) => {
  const profile = fs.mkdtempSync(path.join(os.tmpdir(), `getly-one-${w}-`));
  while (next < todo.length) await run(todo[next++], profile);
  fs.rmSync(profile, { recursive: true, force: true });
}));
if (failed.length) fs.writeFileSync(path.join(dest, 'failed.txt'), failed.join('\n'));
console.log(`Finished. ${todo.length - failed.length} exported, ${failed.length} failed.`);
