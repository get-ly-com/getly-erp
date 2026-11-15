#!/usr/bin/env node
// Generates starter country packs via the Anthropic Messages API (forced tool-use => schema-shaped JSON).
// Usage: node scripts/generate-country-packs.js [--only=AE,SA] [--force] [--concurrency=5]
// Requires ANTHROPIC_API_KEY in env (never printed). Contract: data/country-packs/SCHEMA.md
const fs = require('fs');
const path = require('path');
const { PACK_DIR, IFRS_CODES, COA_TYPES, TAX_KINDS, COUNTRIES } = require('./country-pack-common');

const MODEL = 'claude-haiku-5-5';
const MAX_TOKENS = 5000;
const args = process.argv.slice(2);
const flag = n => args.find(a => a === `--${n}` || a.startsWith(`--${n}=`));
const flagVal = n => { const f = flag(n); return f && f.includes('=') ? f.split('=')[1] : null; };
const FORCE = !!flag('force');
const ONLY = flagVal('only') ? flagVal('only').toUpperCase().split(',').map(s => s.trim()).filter(Boolean) : null;
const CONCURRENCY = parseInt(flagVal('concurrency') || '5', 10);
const API_KEY = process.env.ANTHROPIC_API_KEY;
const TODAY = new Date().toISOString().slice(0, 10);

const S = t => ({ type: t });
const N = { type: ['number', 'null'] };
const STR = { type: ['string', 'null'] };
const DATE = { type: ['string', 'null'], description: 'YYYY-MM-DD' };
const INPUT_SCHEMA = {
  type: 'object',
  required: ['locale', 'gaap', 'coa', 'taxes', 'withholding', 'corporate_tax', 'einvoicing', 'invoice_requirements', 'payroll', 'holidays', 'banking', 'sources', 'verify_notes'],
  properties: {
    locale: { type: 'object', required: ['currency', 'languages', 'date_format', 'number_format', 'fiscal_year_start', 'week_start', 'timezone'], properties: {
      currency: { type: 'string', description: 'ISO 4217, 3 uppercase letters' }, languages: { type: 'array', items: S('string'), description: 'ISO 639-1' },
      date_format: STR, number_format: STR, fiscal_year_start: { type: ['string', 'null'], description: 'MM-DD' },
      week_start: { type: ['string', 'null'], enum: ['monday', 'sunday', 'saturday', null] }, timezone: { type: ['string', 'null'], description: 'IANA, primary' } } },
    gaap: { type: 'object', required: ['framework', 'ifrs_status', 'local_book_needed'], properties: {
      framework: { type: 'string', description: 'IFRS | IFRS_SME | local GAAP name' }, ifrs_status: { type: ['string', 'null'], enum: ['required', 'permitted', 'not_permitted', null] }, local_book_needed: { type: ['boolean', 'null'] } } },
    coa: { type: 'array', description: '20-30 local statutory accounts', items: { type: 'object', required: ['code', 'name', 'type', 'ifrs_code'], properties: {
      code: S('string'), name: S('string'), type: { type: 'string', enum: COA_TYPES }, ifrs_code: { type: 'string', enum: IFRS_CODES } } } },
    taxes: { type: 'array', items: { type: 'object', required: ['code', 'name', 'kind', 'rates'], properties: {
      code: S('string'), name: S('string'), kind: { type: 'string', enum: TAX_KINDS },
      rates: { type: 'array', items: { type: 'object', required: ['category', 'rate', 'from'], properties: { category: S('string'), rate: N, from: DATE } } },
      registration_threshold: N, filing_frequency: STR, reverse_charge_b2b: { type: ['boolean', 'null'] } } } },
    withholding: { type: 'array', items: { type: 'object', required: ['service', 'rate'], properties: { service: S('string'), rate: N, note: STR } } },
    corporate_tax: { type: 'object', required: ['rate'], properties: { rate: N, threshold: N, note: STR } },
    einvoicing: { type: 'object', required: ['mandate'], properties: {
      mandate: { type: 'string', enum: ['live', 'phased', 'planned', 'none', 'unknown'] }, system: STR, from: DATE, format: STR, aggregator_supported: { type: ['boolean', 'null'] } } },
    invoice_requirements: { type: 'array', items: S('string') },
    payroll: { type: 'object', properties: {
      social_security: { type: 'array', items: { type: 'object', required: ['name'], properties: { name: S('string'), employer_pct: N, employee_pct: N } } },
      end_of_service: STR, income_tax: STR } },
    holidays: { type: 'array', description: 'fixed-date public holidays (YYYY-MM-DD)', items: { type: 'object', required: ['date', 'name'], properties: { date: S('string'), name: S('string') } } },
    banking: { type: 'object', properties: { payment_file_formats: { type: 'array', items: S('string') }, iban: { type: ['boolean', 'null'] } } },
    sources: { type: 'array', items: S('string'), description: 'official URLs (tax authority etc.)' },
    verify_notes: { type: 'array', items: S('string') },
  },
};

const EXAMPLE = '{"locale":{"currency":"AED","languages":["ar","en"],"date_format":"DD/MM/YYYY","number_format":"1,234.56","fiscal_year_start":"01-01","week_start":"monday","timezone":"Asia/Dubai"},"gaap":{"framework":"IFRS","ifrs_status":"required","local_book_needed":false},"coa":[{"code":"1101","name":"Cash in hand","type":"asset","ifrs_code":"1000"},{"code":"2201","name":"VAT payable","type":"liability","ifrs_code":"2200"}],"taxes":[{"code":"VAT","name":"VAT","kind":"vat","rates":[{"category":"standard","rate":5,"from":"2018-01-01"},{"category":"zero","rate":0,"from":"2018-01-01"},{"category":"exempt","rate":0,"from":"2018-01-01"}],"registration_threshold":375000,"filing_frequency":"quarterly","reverse_charge_b2b":true}],"withholding":[{"service":"non_resident_services","rate":0,"note":""}],"corporate_tax":{"rate":9,"threshold":375000,"note":""},"einvoicing":{"mandate":"planned","system":"UAE FTA e-invoicing (Peppol)","from":"2026-07-01","format":"peppol_pint_ae","aggregator_supported":true},"invoice_requirements":["seller TRN","buyer TRN for B2B","tax amount per line"],"payroll":{"social_security":[{"name":"GPSSA (nationals only)","employer_pct":12.5,"employee_pct":5}],"end_of_service":"21 days basic pay per year for first 5 years, 30 days after","income_tax":"none"},"holidays":[{"date":"2026-12-02","name":"National Day"}],"banking":{"payment_file_formats":["WPS SIF","SWIFT MT103"],"iban":true},"sources":["https://tax.gov.ae"],"verify_notes":["Corporate tax small business relief rules change often"]}';

const IFRS_HINT = '1000 cash/bank, 1200 trade receivables, 1250 other receivables/prepaid/input VAT, 1400 inventory, 1500 PPE, 1800 accumulated depreciation/intangibles, 2000 trade payables, 2100 accrued liabilities, 2160 payroll payable, 2170 social security payable, 2200 output VAT/sales tax payable, 2400 income tax payable, 2500 short-term loans, 2550 other current liabilities, 2600 long-term debt, 2700 provisions/end-of-service, 3100 share capital, 3200 retained earnings/reserves, 4000 revenue, 5000 cost of sales, 6000 operating expenses, 6100 salaries, 6200 rent/utilities, 7100 foreign exchange gains and losses only, 7200 finance costs/FX, 8000 income tax expense';

function buildPrompt(c) {
  return `Produce a starter ERP country pack for ${c.name} (${c.iso2}) as of ${TODAY} by calling save_country_pack.
Rules: rates are percentages (5 = 5%). Dates YYYY-MM-DD. Use null for anything unknown; never guess silently; list every doubt in verify_notes.
taxes: the national VAT/GST with its CURRENT standard rate as category "standard" (add older rates only with correct "from" dates), plus reduced/zero/exempt categories. If there is no national VAT/GST (e.g. US: state/local sales tax only) use one tax with kind "sales_tax" and rates [], and explain in verify_notes.
coa: 20-30 key accounts from the local statutory chart (local codes; English names ok). type must match ifrs_code: 1xxx asset, 2xxx liability, 3xxx equity, 4000 revenue (also use 4000 for other income, interest income and gains), 7100 is ONLY for foreign exchange differences, 5000/6000/6100/6200/7200/8000 expense. ifrs_code meanings: ${IFRS_HINT}.
holidays: fixed-date public holidays for ${+TODAY.slice(0, 4) + 1}; omit lunar ones unless date is officially fixed (note in verify_notes).
einvoicing.mandate: live|phased|planned|none|unknown. Keep strings short; max 6 sources, max 8 verify_notes.
Example (UAE, abbreviated): ${EXAMPLE}`;
}

const sleep = ms => new Promise(r => setTimeout(r, ms));
const usage = { input: 0, output: 0 };

async function callApi(c) {
  const body = {
    model: MODEL, max_tokens: MAX_TOKENS,
    tools: [{ name: 'save_country_pack', description: 'Save the country pack', input_schema: INPUT_SCHEMA }],
    tool_choice: { type: 'tool', name: 'save_country_pack' },
    messages: [{ role: 'user', content: buildPrompt(c) }],
  };
  let lastErr = 'retries exhausted';
  for (let attempt = 0; attempt < 6; attempt++) {
    let res;
    try {
      res = await fetch('https://api.anthropic.com/v1/messages', {
        method: 'POST',
        headers: { 'content-type': 'application/json', 'x-api-key': API_KEY, 'anthropic-version': '2023-06-01' },
        body: JSON.stringify(body),
      });
    } catch (e) { lastErr = e.message; await sleep(2000 * 2 ** attempt); continue; }
    if (res.status === 429 || res.status >= 500) {
      lastErr = `HTTP ${res.status}`;
      const ra = parseFloat(res.headers.get('retry-after') || '0');
      await sleep(Math.max(ra * 1000, 2000 * 2 ** attempt) + Math.random() * 500);
      continue;
    }
    const json = await res.json();
    if (!res.ok) throw new Error(`HTTP ${res.status}: ${json?.error?.message || 'error'}`);
    usage.input += json.usage?.input_tokens || 0; usage.output += json.usage?.output_tokens || 0;
    if (json.stop_reason === 'max_tokens') throw new Error('truncated at max_tokens');
    const tool = (json.content || []).find(b => b.type === 'tool_use');
    if (!tool) throw new Error(`no tool_use (stop_reason=${json.stop_reason})`);
    return { input: tool.input, usage: json.usage };
  }
  throw new Error(lastErr);
}

function assemble(c, x) {
  return {
    schema_version: 1, country: c.iso2, name: c.name, status: 'starter', verified_by: null, generated_at: TODAY,
    locale: x.locale, gaap: x.gaap, coa: x.coa || [], taxes: x.taxes || [], withholding: x.withholding || [],
    corporate_tax: x.corporate_tax || { rate: null, threshold: null, note: null }, einvoicing: x.einvoicing || { mandate: 'unknown' },
    invoice_requirements: x.invoice_requirements || [], payroll: x.payroll || {}, holidays: x.holidays || [],
    banking: x.banking || {}, sources: x.sources || [], verify_notes: x.verify_notes || [],
  };
}

function writeIndex() {
  const rows = [];
  for (const f of fs.readdirSync(PACK_DIR).filter(f => /^[A-Z]{2}\.json$/.test(f)).sort()) {
    try {
      const p = JSON.parse(fs.readFileSync(path.join(PACK_DIR, f), 'utf8'));
      const t = (p.taxes || []).find(t => t.kind === 'vat' || t.kind === 'gst') || null;
      const std = t && (t.rates || []).filter(r => r.category === 'standard').sort((a, b) => String(b.from).localeCompare(String(a.from)))[0];
      rows.push({ country: p.country, name: p.name, status: p.status, currency: p.locale?.currency ?? null,
        vat_standard_rate: std ? std.rate : null, einvoicing_mandate: p.einvoicing?.mandate ?? null });
    } catch (e) { console.warn(`index: skip ${f}: ${e.message}`); }
  }
  fs.writeFileSync(path.join(PACK_DIR, 'index.json'), JSON.stringify(rows, null, 2) + '\n');
  return rows.length;
}

async function main() {
  if (!API_KEY) { console.error('ANTHROPIC_API_KEY not set'); process.exit(1); }
  fs.mkdirSync(PACK_DIR, { recursive: true });
  let list = COUNTRIES;
  if (ONLY) {
    const unknown = ONLY.filter(i => !COUNTRIES.some(c => c.iso2 === i));
    if (unknown.length) { console.error(`Unknown ISO2: ${unknown.join(',')}`); process.exit(1); }
    list = COUNTRIES.filter(c => ONLY.includes(c.iso2));
  }
  const todo = list.filter(c => FORCE || !fs.existsSync(path.join(PACK_DIR, `${c.iso2}.json`)));
  console.log(`${todo.length} to generate (${list.length - todo.length} skipped), model ${MODEL}, concurrency ${CONCURRENCY}`);
  const failed = [];
  let i = 0;
  async function worker() {
    while (i < todo.length) {
      const c = todo[i++];
      try {
        const { input, usage: u } = await callApi(c);
        fs.writeFileSync(path.join(PACK_DIR, `${c.iso2}.json`), JSON.stringify(assemble(c, input), null, 2) + '\n');
        console.log(`ok   ${c.iso2} ${c.name} (in ${u.input_tokens}, out ${u.output_tokens})`);
      } catch (e) { failed.push(c.iso2); console.error(`FAIL ${c.iso2}: ${e.message}`); }
    }
  }
  await Promise.all(Array.from({ length: Math.min(CONCURRENCY, todo.length) }, worker));
  const n = writeIndex();
  console.log(`index.json: ${n} packs. Tokens: input ${usage.input}, output ${usage.output}`);
  if (failed.length) { console.error(`Failed: ${failed.join(',')}`); process.exit(1); }
}
main().catch(e => { console.error(e.message); process.exit(1); });
