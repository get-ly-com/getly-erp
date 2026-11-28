#!/usr/bin/env node
// Get-ly flow test runner: brand-new company per country x trade, A to Z, on the LOCAL test database.
// Every flow runs inside BEGIN ... ROLLBACK, so the database is unchanged afterwards.
//
//   node scripts/flow-test/run.mjs --tier 0            UAE x commercial cleaning
//   node scripts/flow-test/run.mjs --tier 1            every country x commercial cleaning
//   node scripts/flow-test/run.mjs --tier 2            UAE x every trade
//   node scripts/flow-test/run.mjs --tier 3            every country x one trade per pack
//   node scripts/flow-test/run.mjs --tier 4            every country x every trade
//   --country AE,SA   --trade <code>   --pack cleaning_facility   --workers 8   --limit 100
//   --container supabase_db_getly-flowtest   --install (reload run_flow.sql first)
//
// Results: scripts/flow-test/results/<name>.json and <name>.html (grid + failures grouped by cause).

import { spawn, execFileSync } from 'node:child_process';
import { mkdirSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const args = Object.fromEntries(process.argv.slice(2).reduce((acc, a, i, all) => {
  if (a.startsWith('--')) acc.push([a.slice(2), all[i + 1] && !all[i + 1].startsWith('--') ? all[i + 1] : true]);
  return acc;
}, []));
const container = args.container || 'supabase_db_getly-flowtest';
const workers = Math.max(1, Number(args.workers || 4));
const tier = args.tier === undefined ? null : String(args.tier);
const GOLDEN_COUNTRY = 'AE';
const GOLDEN_TRADE = 'administrative_16.cleaning_maintenance.commercial_cleaning';

const env = { ...process.env, MSYS_NO_PATHCONV: '1' };
function psql(sql) {
  return execFileSync('docker', ['exec', '-i', container, 'psql', '-U', 'postgres', '-At', '-v', 'ON_ERROR_STOP=1', '-q'],
    { input: sql, env, maxBuffer: 1 << 28 }).toString();
}
const lit = (s) => `'${String(s).replace(/'/g, "''")}'`;

// local only: the live project always has supabase_migrations
const live = psql("SELECT to_regclass('supabase_migrations.schema_migrations') IS NOT NULL;").trim();
if (live === 't') { console.error('Refusing: this database has supabase_migrations, so it looks like a live project.'); process.exit(1); }

if (args.install) {
  execFileSync('docker', ['cp', join(here, 'run_flow.sql'), `${container}:/tmp/run_flow.sql`], { env });
  execFileSync('docker', ['exec', container, 'psql', '-U', 'postgres', '-q', '-v', 'ON_ERROR_STOP=1', '-f', '/tmp/run_flow.sql'], { env, stdio: ['ignore', 'ignore', 'inherit'] });
  console.log('run_flow.sql installed');
}

// pick countries and trades
const allCountries = psql('SELECT country FROM accounting.country_packs ORDER BY country;').trim().split('\n');
const tradeRows = psql("SELECT code || '|' || coalesce(pack, '') || '|' || name FROM flowtest.trades ORDER BY code;").trim().split('\n')
  .map((l) => { const [code, pack, ...name] = l.split('|'); return { code, pack, name: name.join('|') }; });
const onePerPack = [...new Map(tradeRows.map((t) => [t.pack, t])).values()];
// the golden trade stands for its own pack
const cleaningIdx = onePerPack.findIndex((t) => t.pack === 'cleaning_facility');
if (cleaningIdx >= 0) onePerPack[cleaningIdx] = tradeRows.find((t) => t.code === GOLDEN_TRADE) || onePerPack[cleaningIdx];

let countries = allCountries;
let trades = tradeRows;
if (tier === '0') { countries = [GOLDEN_COUNTRY]; trades = tradeRows.filter((t) => t.code === GOLDEN_TRADE); }
if (tier === '1') { trades = tradeRows.filter((t) => t.code === GOLDEN_TRADE); }
if (tier === '2') { countries = [GOLDEN_COUNTRY]; }
if (tier === '3') { trades = onePerPack; }
if (args.country) countries = String(args.country).toUpperCase().split(',');
if (args.trade) trades = tradeRows.filter((t) => String(args.trade).split(',').includes(t.code));
if (args.pack) trades = tradeRows.filter((t) => String(args.pack).split(',').includes(t.pack));
if (tier === null && !args.country && !args.trade && !args.pack) { console.error('Choose --tier 0-4 or --country/--trade/--pack'); process.exit(1); }

let jobs = countries.flatMap((c) => trades.map((t) => ({ country: c, trade: t.code, pack: t.pack, name: t.name })));
if (args.limit) jobs = jobs.slice(0, Number(args.limit));
console.log(`${jobs.length} flows (${countries.length} countries x ${trades.length} trades), ${workers} workers`);

const compact = jobs.length > 3000;
// each worker: one psql process fed a stream of BEGIN; SELECT ...; ROLLBACK;
const results = [];
const started = Date.now();
let done = 0;
function runWorker(slice) {
  return new Promise((resolve, reject) => {
    const p = spawn('docker', ['exec', '-i', container, 'psql', '-U', 'postgres', '-At', '-q'], { env });
    let buf = '';
    let errText = '';
    p.stdout.on('data', (d) => {
      buf += d;
      let nl;
      while ((nl = buf.indexOf('\n')) >= 0) {
        const line = buf.slice(0, nl); buf = buf.slice(nl + 1);
        if (!line.startsWith('@@')) continue;
        const [country, trade, json] = line.slice(2).split('\t');
        const job = slice.find((j) => j.country === country && j.trade === trade);
        const steps = JSON.parse(json);
        // big runs keep only failed steps, so memory and the JSON file stay small
        results.push({ ...job, steps: compact ? steps.filter((s) => s.ok === false) : steps });
        done++;
        if (done % 25 === 0 || done === jobs.length) {
          const rate = done / ((Date.now() - started) / 1000);
          process.stdout.write(`\r${done}/${jobs.length}  ${rate.toFixed(1)}/s  eta ${Math.round((jobs.length - done) / rate)}s   `);
        }
      }
    });
    p.stderr.on('data', (d) => { errText += d; });
    p.on('close', (code) => (code === 0 ? resolve() : reject(new Error(errText || `psql exited ${code}`))));
    for (const j of slice) {
      p.stdin.write(`BEGIN;\nSELECT '@@' || ${lit(j.country)} || E'\\t' || ${lit(j.trade)} || E'\\t' || flowtest.run_safe(${lit(j.country)}, ${lit(j.trade)})::text;\nROLLBACK;\n`);
    }
    p.stdin.end();
  });
}
const slices = Array.from({ length: workers }, (_, w) => jobs.filter((_, i) => i % workers === w)).filter((s) => s.length);
await Promise.all(slices.map(runWorker));
console.log(`\nfinished in ${Math.round((Date.now() - started) / 1000)}s`);

// summarise
const stepNames = [...new Set(results.flatMap((r) => r.steps.map((s) => s.step.replace(/ INV-\d+/, '').replace(/ in [A-Z]{3}$/, '').replace(/= [A-Z?]{1,3}$/, '').replace(/rate [\d.]+%/, 'rate').replace(/pack \S+$/, 'pack').trim())))];
const norm = (s) => s.replace(/ INV-\d+/, '').replace(/ in [A-Z]{3}$/, '').replace(/= [A-Z?]{1,3}$/, '').replace(/rate [\d.]+%/, 'rate').replace(/pack \S+$/, 'pack').trim();
for (const r of results) {
  r.fails = r.steps.filter((s) => s.ok === false).map((s) => norm(s.step));
  r.pass = r.fails.length === 0;
}
const causes = new Map();
for (const r of results) for (const s of r.steps.filter((x) => x.ok === false)) {
  const detail = typeof s.detail === 'string' ? s.detail.replace(/[0-9a-f]{8}-[0-9a-f-]{27}/g, '<id>') : '';
  const key = `${norm(s.step)} :: ${detail}`;
  const c = causes.get(key) || { step: norm(s.step), detail, count: 0, examples: [] };
  c.count++; if (c.examples.length < 5) c.examples.push(`${r.country} ${r.trade}`);
  causes.set(key, c);
}
const causeList = [...causes.values()].sort((a, b) => b.count - a.count);
const passCount = results.filter((r) => r.pass).length;
console.log(`all steps green: ${passCount}/${results.length}`);
for (const c of causeList.slice(0, 12)) console.log(`  ${String(c.count).padStart(6)}  ${c.step}${c.detail ? ' - ' + c.detail.slice(0, 110) : ''}`);

// write files
const name = args.name || (tier !== null ? `tier${tier}` : 'custom') + '-' + new Date().toISOString().slice(0, 16).replace(/[:T]/g, '');
const outDir = join(here, 'results');
mkdirSync(outDir, { recursive: true });
writeFileSync(join(outDir, `${name}.json`), JSON.stringify({ name, at: new Date().toISOString(), countries, trades: trades.map((t) => t.code), causes: causeList, results }, null, 1));

const esc = (s) => String(s ?? '').replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));
const cell = (r, step) => {
  const s = r.steps.find((x) => norm(x.step) === step);
  if (!s) return '<td class="na">·</td>';
  const tip = esc(typeof s.detail === 'string' ? s.detail : JSON.stringify(s.detail ?? '')).slice(0, 400);
  return s.ok === true ? `<td class="ok" title="${tip}">✓</td>` : s.ok === false ? `<td class="bad" title="${tip}">✗</td>` : `<td class="info" title="${tip}">i</td>`;
};
const rows = results.sort((a, b) => a.country.localeCompare(b.country) || a.trade.localeCompare(b.trade));
const showGrid = rows.length <= 3000;
const html = `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Flow test ${esc(name)}</title><style>
:root{--bg:#fff;--fg:#1a1a1a;--mut:#666;--ok:#1f8a4c;--bad:#c62828;--info:#8a8a8a;--line:#e5e5e5}
@media (prefers-color-scheme:dark){:root{--bg:#141414;--fg:#eee;--mut:#999;--line:#2a2a2a}}
body{background:var(--bg);color:var(--fg);font:14px system-ui,sans-serif;margin:0;padding:16px}
h1{font-size:20px;margin:0 0 4px}p{color:var(--mut);margin:0 0 16px}
table{border-collapse:collapse;font-size:12px}th,td{border:1px solid var(--line);padding:3px 6px;text-align:center}
th{position:sticky;top:0;background:var(--bg);writing-mode:vertical-rl;transform:rotate(180deg);max-height:180px;font-weight:500}
td.l{text-align:left;white-space:nowrap}.ok{color:var(--ok)}.bad{color:#fff;background:var(--bad)}.info{color:var(--info)}.na{color:var(--line)}
.wrap{overflow:auto;max-height:80vh}.causes td{text-align:left}.causes th{writing-mode:horizontal-tb;transform:none}
</style></head><body>
<h1>Flow test: ${esc(name)}</h1>
<p>${results.length} flows · ${passCount} fully green · ${countries.length} countries × ${trades.length} trades · local database, every flow rolled back</p>
<h2>Failures by cause</h2>
<table class="causes"><tr><th>Flows</th><th>Step</th><th>Error</th><th>Examples</th></tr>
${causeList.map((c) => `<tr><td>${c.count}</td><td>${esc(c.step)}</td><td>${esc(c.detail)}</td><td>${esc(c.examples.join(', '))}</td></tr>`).join('\n')}
</table>
${showGrid ? `<h2>Every flow</h2><div class="wrap"><table><tr><th>Country</th><th>Trade</th>${stepNames.map((s) => `<th>${esc(s)}</th>`).join('')}</tr>
${rows.map((r) => `<tr><td class="l">${esc(r.country)}</td><td class="l" title="${esc(r.trade)}">${esc(r.name)}</td>${stepNames.map((s) => cell(r, s)).join('')}</tr>`).join('\n')}
</table></div>` : '<p>Too many flows for a full grid; see the JSON file.</p>'}
</body></html>`;
writeFileSync(join(outDir, `${name}.html`), html);
console.log(`results: ${join(outDir, name + '.html')}`);
