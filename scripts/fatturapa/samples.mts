// Writes sample FatturaPA files from frontend/lib/fatturapa.ts for the XSD and SDI-check run (validate.py).
//   node --experimental-strip-types scripts/fatturapa/samples.mts <out-folder>
import { mkdirSync, writeFileSync } from 'node:fs';
import { register } from 'node:module';
// The libraries import each other without the .ts extension (as Next.js does); add it for Node
register('data:text/javascript,' + encodeURIComponent(`export async function resolve(s, c, next) {
  try { return await next(s, c); } catch (e) { if (s.startsWith('.') && !s.endsWith('.ts')) return next(s + '.ts', c); throw e; } }`), import.meta.url);
const { build, check, fromData, selfInvoice } = await import('../../frontend/lib/fatturapa.ts');

const out = process.argv[2] || 'fatturapa-out';
mkdirSync(out, { recursive: true });

const seller = { name: 'Officine Rossi S.r.l.', street: 'Via Roma 10', city: 'Milano', postal_code: '20121', country: 'IT', vat_id: 'IT01234567897',
  phone: '+39 02 1234567', email: 'fatture@officinerossi.it', iban: 'IT60X0542811101000000123456', bic: 'BPMOIT22' };
const it = { legal_name: 'Officine Rossi S.r.l.', vat_id: '01234567897', codice_fiscale: '01234567897', regime: 'RF01', street: 'Via Roma', civic: '10',
  cap: '20121', city: 'Milano', province: 'MI', rea_office: 'MI', rea_number: '1234567', share_capital: 10000, sole_shareholder: 'SM' as const, liquidation: 'LN' as const,
  phone: '+39 02 1234567', email: 'fatture@officinerossi.it', iban: 'IT60X0542811101000000123456', bic: 'BPMOIT22', bank_name: 'Banca Popolare di Milano', payment_method: 'MP05', esigibilita: 'I' as const };
const itBuyer = { name: 'Bianchi Costruzioni S.p.A.', street: 'Corso Italia 5', city: 'Torino', postal_code: '10121', country: 'IT', vat_id: '09876543217', email: 'amministrazione@bianchi.it' };
const base = { currency: 'EUR', due_date: '2026-12-22', preceding: null, credit: null, customer_id: null };
const l = (description: string, quantity: number, unit_price: number, rate: number, category: string | null = 'S', exemption_code: string | null = null, exemption_reason: string | null = null) =>
  ({ description, quantity, unit_price, rate, category, exemption_code, exemption_reason });

const samples: { name: string; data: any; progressive: string }[] = [
  { name: 'standard-b2b', progressive: '00001', data: { ...base, id: 'a1', kind: 'invoice', number: 'FT-2026/0042', issue_date: '2026-11-20', description: 'Fornitura ricambi e assistenza tecnica',
    amount: 1506.98, tax_amount: 257, seller, buyer: itBuyer, it, it_buyer: { recipient_code: 'M5UXCR1', province: 'TO', civic: '5' },
    lines: [l('Cuscinetto mandrino tipo A', 4, 212.5, 22), l('Manuale tecnico (stampa)', 2, 49.99, 4), l('Intervento tecnico, 2,5 ore', 2.5, 120, 22)] } },
  { name: 'credit-note-td04', progressive: '00002', data: { ...base, id: 'a2', kind: 'credit_note', number: 'NC-2026/0007', issue_date: '2026-11-21', due_date: null, description: null,
    amount: 1506.98, tax_amount: 257, preceding: { number: 'FT-2026/0042', date: '2026-11-20' }, credit: { amount: 259.25, tax_amount: 46.75, reason: 'Reso di un cuscinetto' },
    seller, buyer: itBuyer, it, it_buyer: { recipient_code: 'M5UXCR1', province: 'TO' }, lines: [l('Cuscinetto mandrino tipo A', 1, 212.5, 22)] } },
  { name: 'reverse-charge-n6', progressive: '00003', data: { ...base, id: 'a3', kind: 'invoice', number: 'FT-2026/0043', issue_date: '2026-11-20', description: 'Subappalto lavori edili cantiere Via Po',
    amount: 8000, tax_amount: 0, seller, buyer: { ...itBuyer, vat_treatment: 'reverse_charge' }, it, it_buyer: { recipient_code: 'M5UXCR1', province: 'TO', reverse_natura: 'N6.3' },
    lines: [l('Opere murarie in subappalto, SAL n. 2', 1, 8000, 0, 'Z', null, null)] } },
  { name: 'bollo-exempt-n4', progressive: '00004', data: { ...base, id: 'a4', kind: 'invoice', number: 'FT-2026/0044', issue_date: '2026-11-20', description: 'Corso di formazione professionale',
    amount: 450, tax_amount: 0, seller, buyer: { ...itBuyer, name: 'Mario Verdi', vat_id: null }, it,
    it_buyer: { recipient_code: '0000000', codice_fiscale: 'RSSMRA85T10A562S', province: 'TO', first_name: 'Mario', last_name: 'Verdi' },
    lines: [l('Corso di formazione, 3 giornate', 3, 150, 0, 'E', 'N4', 'Esente art. 10 c.1 n. 20 DPR 633/72')] } },
  { name: 'intra-eu-n3-2', progressive: '00005', data: { ...base, id: 'a5', kind: 'invoice', number: 'FT-2026/0045', issue_date: '2026-11-20', description: null,
    amount: 5100, tax_amount: 0, seller, buyer: { name: 'Muster Maschinenbau GmbH', street: 'Hauptstrasse 12', city: 'Berlin', postal_code: '10115', country: 'DE', vat_id: 'DE123456789', vat_treatment: 'intra_eu' }, it, it_buyer: null,
    lines: [l('Testa di fresatura CNC', 1, 5100, 0, 'Z')] } },
  { name: 'split-payment', progressive: '00006', data: { ...base, id: 'a6', kind: 'invoice', number: 'FT-2026/0046', issue_date: '2026-11-20', description: 'Manutenzione impianti',
    amount: 1220, tax_amount: 220, seller, buyer: { ...itBuyer, name: 'Ferrovie Esempio S.p.A.' }, it, it_buyer: { recipient_code: 'A4707H7', province: 'RM', split_payment: true },
    lines: [l('Manutenzione trimestrale impianti', 1, 1000, 22)] } }
];

let bad = 0;
const report: string[] = [];
for (const s of samples) {
  const doc = fromData(s.data, { progressive: s.progressive, today: '2026-11-22' });
  const c = check(doc, '2026-11-22');
  const { xml } = build(doc);
  writeFileSync(`${out}/${s.name}.xml`, xml);
  report.push(`${s.name}: check ${c.ok ? 'ok' : 'MISSING ' + c.missing.map((m) => m.label).join('; ')}${c.warnings.length ? ' | warnings: ' + c.warnings.join(' ') : ''} | bollo ${doc.bollo}`);
  if (!c.ok) bad++;
}
// TD17: services bought from a German supplier, Italian VAT added by the buyer
const td17 = selfInvoice({ type: 'TD17', number: 'AF-2026/0003', date: '2026-11-20', progressive: '00007',
  supplier: { name: 'Cloud Services GmbH', street: 'Torstrasse 1', city: 'Berlin', cap: '10119', country: 'DE', vat_country: 'DE', vat_id: 'DE811111111' },
  me: { name: it.legal_name, vat_id: it.vat_id, codice_fiscale: it.codice_fiscale, street: 'Via Roma', civic: '10', cap: '20121', city: 'Milano', province: 'MI' },
  supplier_invoice: { number: 'R-99812', date: '2026-11-05' }, lines: [{ description: 'Abbonamento software ottobre 2026', quantity: 1, unit_price: 300, rate: 22 }] });
const c17 = check(td17, '2026-11-22');
writeFileSync(`${out}/self-invoice-td17.xml`, build(td17).xml);
report.push(`self-invoice-td17: check ${c17.ok ? 'ok' : 'MISSING ' + c17.missing.map((m) => m.label).join('; ')}`);
if (!c17.ok) bad++;
console.log(report.join('\n'));
console.log(bad ? `${bad} samples fail the pre-check` : 'all samples pass the pre-check');
