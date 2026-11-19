#!/usr/bin/env node
// Deterministic validation of data/country-packs/<ISO2>.json against SCHEMA.md + known-fact spot checks.
// Usage: node scripts/validate-country-packs.js [--only=AE,SA] [--fix]   (--fix only reports; nothing is changed)
// Exit 1 if any errors.
const fs = require('fs');
const path = require('path');
const { PACK_DIR, IFRS_CODES, COA_TYPES, TAX_KINDS } = require('./country-pack-common');

const args = process.argv.slice(2);
const onlyArg = args.find(a => a.startsWith('--only='));
const ONLY = onlyArg ? onlyArg.split('=')[1].toUpperCase().split(',') : null;

// Known facts: standard VAT/GST rate (null = no national VAT) + currency
const KNOWN = {
  GB: [20, 'GBP'], DE: [19, 'EUR'], FR: [20, 'EUR'], AE: [5, 'AED'], SA: [15, 'SAR'], PK: [18, 'PKR'],
  IN: [18, 'INR'], NL: [21, 'EUR'], IT: [22, 'EUR'], ES: [21, 'EUR'], AU: [10, 'AUD'], NZ: [15, 'NZD'],
  SG: [9, 'SGD'], ZA: [15, 'ZAR'], EG: [14, 'EGP'], TR: [20, 'TRY'], JP: [10, 'JPY'], US: [null, 'USD'],
};
const TYPE_BY_IFRS = c => c < '2000' ? ['asset'] : c < '3000' ? ['liability'] : c < '4000' ? ['equity']
  : c === '4000' ? ['revenue'] : c === '7100' ? ['revenue','expense'] : ['expense'];

const isDate = s => typeof s === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(s) && !isNaN(Date.parse(s + 'T00:00:00Z'))
  && new Date(s + 'T00:00:00Z').toISOString().slice(0, 10) === s;
const isRate = r => typeof r === 'number' && r >= 0 && r <= 100;

function standardRate(p) {
  const t = (p.taxes || []).find(t => t.kind === 'vat' || t.kind === 'gst');
  if (!t) return undefined;
  const std = (t.rates || []).filter(r => r.category === 'standard')
    .sort((a, b) => String(b.from).localeCompare(String(a.from)))[0];
  return std ? std.rate : undefined;
}

function validate(file) {
  const E = [], W = [];
  const iso = path.basename(file, '.json');
  let p;
  try { p = JSON.parse(fs.readFileSync(file, 'utf8')); } catch (e) { return { iso, E: [`invalid JSON: ${e.message}`], W }; }
  if (p.schema_version !== 1) E.push(`schema_version must be 1 (got ${p.schema_version})`);
  if (p.country !== iso) E.push(`country "${p.country}" != filename ${iso}`);
  if (p.status !== 'starter') E.push(`status must be "starter" (got ${p.status})`);
  if (!p.name) E.push('name missing');
  if (!isDate(p.generated_at)) E.push(`generated_at not ISO date: ${p.generated_at}`);
  const cur = p.locale?.currency;
  if (typeof cur !== 'string' || !/^[A-Z]{3}$/.test(cur)) E.push(`currency not ISO 4217: ${cur}`);
  const fy = p.locale?.fiscal_year_start;
  if (fy != null && !/^(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])$/.test(fy)) E.push(`fiscal_year_start not MM-DD: ${fy}`);
  if (!p.gaap?.framework) E.push('gaap.framework missing');

  // COA
  if (!Array.isArray(p.coa) || p.coa.length === 0) E.push('coa empty');
  const seen = new Set();
  for (const a of p.coa || []) {
    const id = `coa ${a.code}`;
    if (!a.code) E.push('coa entry without code');
    if (seen.has(a.code)) E.push(`${id}: duplicate code`); seen.add(a.code);
    if (!IFRS_CODES.includes(a.ifrs_code)) E.push(`${id}: ifrs_code ${a.ifrs_code} not allowed`);
    if (!COA_TYPES.includes(a.type)) E.push(`${id}: bad type ${a.type}`);
    else if (IFRS_CODES.includes(a.ifrs_code) && !TYPE_BY_IFRS(a.ifrs_code).includes(a.type))
      W.push(`${id} (${a.name}): type ${a.type} unusual for ifrs_code ${a.ifrs_code}`);
  }
  if ((p.coa || []).length && (p.coa.length < 15)) W.push(`coa only ${p.coa.length} accounts`);

  // Taxes
  for (const t of p.taxes || []) {
    if (!TAX_KINDS.includes(t.kind)) E.push(`tax ${t.code}: bad kind ${t.kind}`);
    for (const r of t.rates || []) {
      if (r.rate !== null && !isRate(r.rate)) E.push(`tax ${t.code}/${r.category}: rate ${r.rate} out of 0..100`);
      if (r.from != null && !isDate(r.from)) E.push(`tax ${t.code}/${r.category}: from not ISO date: ${r.from}`);
    }
  }
  for (const w of p.withholding || []) if (w.rate !== null && w.rate !== undefined && !isRate(w.rate)) E.push(`withholding ${w.service}: rate ${w.rate} out of range`);
  const ct = p.corporate_tax?.rate;
  if (ct !== null && ct !== undefined && !isRate(ct)) E.push(`corporate_tax.rate ${ct} out of range`);
  for (const s of p.payroll?.social_security || [])
    for (const k of ['employer_pct', 'employee_pct']) if (s[k] != null && !isRate(s[k])) E.push(`social_security ${s.name}.${k} ${s[k]} out of range`);
  if (p.einvoicing?.from != null && !isDate(p.einvoicing.from)) E.push(`einvoicing.from not ISO date: ${p.einvoicing.from}`);
  for (const h of p.holidays || []) if (!isDate(h.date)) E.push(`holiday "${h.name}": bad date ${h.date}`);
  if (!Array.isArray(p.verify_notes)) E.push('verify_notes must be an array');

  // Known facts
  const k = KNOWN[iso];
  if (k) {
    const [rate, ccy] = k;
    if (cur !== ccy) E.push(`known fact: currency should be ${ccy}, got ${cur}`);
    const std = standardRate(p);
    if (rate === null) { if (std !== undefined) E.push(`known fact: ${iso} has no national VAT/GST, pack has standard ${std}`); }
    else if (std !== rate) E.push(`known fact: standard VAT/GST should be ${rate}, got ${std}`);
  }
  return { iso, E, W };
}

const files = fs.readdirSync(PACK_DIR).filter(f => /^[A-Z]{2}\.json$/.test(f))
  .filter(f => !ONLY || ONLY.includes(f.slice(0, 2))).sort();
let errs = 0, warns = 0;
for (const f of files) {
  const { iso, E, W } = validate(path.join(PACK_DIR, f));
  errs += E.length; warns += W.length;
  console.log(`${E.length ? 'FAIL' : 'PASS'} ${iso}  (${E.length} errors, ${W.length} warnings)`);
  for (const e of E) console.log(`   ERROR ${e}`);
  for (const w of W) console.log(`   warn  ${w}`);
}
console.log(`\n${files.length} packs, ${errs} errors, ${warns} warnings${args.includes('--fix') ? ' (--fix: report only, nothing changed)' : ''}`);
process.exit(errs ? 1 : 0);
