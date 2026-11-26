// Prints every brochure in out/ to PDF with headless Edge. Skips files already exported, so it can be re-run.
//   node scripts/brochures/export-pdf.mjs "D:/Getly-brochures-pdf" [workers]
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import { execFile } from 'node:child_process';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const src = path.join(here, 'out');
const dest = path.resolve(process.argv[2] || path.join(here, 'pdf'));
const workers = Number(process.argv[3] || 4);
const edge = 'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe';
fs.mkdirSync(dest, { recursive: true });

const files = fs.readdirSync(src).filter((f) => f.endsWith('.html') && f !== 'index.html').sort();
const jobs = files.map((f, i) => ({ html: path.join(src, f), pdf: path.join(dest, `${String(i + 1).padStart(4, '0')}-${f.replace(/\.html$/, '').split('.').pop()}.pdf`) }));
const todo = jobs.filter((j) => !fs.existsSync(j.pdf) || fs.statSync(j.pdf).size < 200000);
console.log(`${jobs.length} brochures, ${todo.length} to export, ${workers} workers -> ${dest}`);

let done = 0, failed = [];
const run = (job, profile) => new Promise((res) => {
  execFile(edge, ['--headless', '--disable-gpu', '--no-pdf-header-footer', '--virtual-time-budget=6000', `--user-data-dir=${profile}`, `--print-to-pdf=${job.pdf}`, pathToFileURL(job.html).href], { timeout: 90000 }, () => {
    const ok = fs.existsSync(job.pdf) && fs.statSync(job.pdf).size >= 200000;
    if (!ok) failed.push(job.html);
    if (++done % 50 === 0 || done === todo.length) console.log(`${done}/${todo.length} done, ${failed.length} failed`);
    res();
  });
});
let next = 0;
await Promise.all(Array.from({ length: workers }, async (_, w) => {
  const profile = fs.mkdtempSync(path.join(os.tmpdir(), `getly-brochure-${w}-`));
  while (next < todo.length) await run(todo[next++], profile);
  fs.rmSync(profile, { recursive: true, force: true });
}));
if (failed.length) fs.writeFileSync(path.join(dest, 'failed.txt'), failed.join('\n'));
console.log(`Finished. ${todo.length - failed.length} exported, ${failed.length} failed.`);
