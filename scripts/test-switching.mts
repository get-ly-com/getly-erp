// Runs the switching mapper over the sample QuickBooks and Xero exports and checks the result.
//   node scripts/test-switching.mts [--payload]     (Node 22.18+ runs TypeScript directly)
import { readFileSync, readdirSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { buildPlan, readFileRows, type SourceId } from '../frontend/lib/switching.ts';

const csv = (text: string) => {
  const rows: string[][] = []; let row: string[] = []; let cell = ''; let q = false;
  for (let i = 0; i < text.length; i += 1) {
    const ch = text[i];
    if (q) { if (ch === '"' && text[i + 1] === '"') { cell += '"'; i += 1; } else if (ch === '"') q = false; else cell += ch; continue; }
    if (ch === '"') q = true; else if (ch === ',') { row.push(cell); cell = ''; }
    else if (ch === '\n') { row.push(cell); rows.push(row); row = []; cell = ''; } else if (ch !== '\r') cell += ch;
  }
  if (cell || row.length) { row.push(cell); rows.push(row); }
  return rows;
};

const root = join(import.meta.dirname, '..', 'samples', 'switching');
const existing = JSON.parse(readFileSync(join(root, 'getly-default-accounts.json'), 'utf8'));
let failed = 0;
const expect = (ok: boolean, what: string) => { if (!ok) { failed += 1; console.log('  FAIL', what); } else console.log('  ok  ', what); };

const cases: { dir: string; source: SourceId; tb: number; ar: number; ap: number; customers: number; items: number }[] = [
  { dir: 'quickbooks', source: 'quickbooks', tb: 29230, ar: 3450, ap: 1980, customers: 3, items: 3 },
  { dir: 'xero', source: 'xero', tb: 30200, ar: 2750, ap: 1200, customers: 3, items: 2 }
];
for (const c of cases) {
  console.log(`\n${c.dir}`);
  const files = readdirSync(join(root, c.dir)).map((name, i) => readFileRows(String(i), name, csv(readFileSync(join(root, c.dir, name), 'utf8'))));
  files.forEach((f) => console.log(`  ${f.name.padEnd(28)} -> ${f.target} (${Math.round(f.confidence * 100)}%) ${JSON.stringify(f.mapping)}`));
  const plan = buildPlan(files, { source: c.source, cutover: '2026-11-01', existing });
  plan.problems.forEach((p) => console.log(`  [${p.severity}] ${p.file} ${p.row ?? ''} ${p.message}`));
  plan.accounts.forEach((a) => console.log(`    ${a.name.padEnd(32)} ${String(a.type).padEnd(9)} -> ${a.code} ${a.action} (${a.reason})`));
  expect(plan.canImport, 'can import');
  expect(Math.abs(plan.totals.debit - c.tb) < 0.005 && Math.abs(plan.totals.credit - c.tb) < 0.005, `trial balance ${plan.totals.debit} / ${plan.totals.credit} = ${c.tb}`);
  expect(plan.totals.receivables === c.ar && plan.totals.invoices === c.ar, `receivables ${plan.totals.receivables}, open invoices ${plan.totals.invoices} = ${c.ar}`);
  expect(plan.totals.payables === c.ap && plan.totals.bills === c.ap, `payables ${plan.totals.payables}, unpaid bills ${plan.totals.bills} = ${c.ap}`);
  expect(plan.payload.customers.length === c.customers, `${plan.payload.customers.length} customers`);
  expect(plan.payload.items.length === c.items, `${plan.payload.items.length} items`);
  expect(!plan.problems.some((p) => p.severity === 'error'), 'no errors');
  if (process.argv.includes('--payload')) writeFileSync(join(root, `${c.dir}-payload.json`), JSON.stringify(plan.payload, null, 1));
}
console.log(failed ? `\n${failed} check(s) failed` : '\nAll checks passed');
process.exit(failed ? 1 : 0);
