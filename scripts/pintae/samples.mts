// Writes PINT AE sample documents from frontend/lib/pintae.ts, then: python -I scripts/pintae/validate.py <rules> <out>/*.xml
// usage: node scripts/pintae/samples.mts <out-folder>
import { mkdirSync, writeFileSync } from 'node:fs';
import { build, check, fromData, type AeData, type AeDoc, type AeParty } from '../../frontend/lib/pintae.ts';

const out = process.argv[2] || 'pintae-out';
mkdirSync(out, { recursive: true });

const seller: AeParty = { name: 'Al Noor Trading LLC', trading_name: 'Al Noor', street: 'Office 1203, Bay Square Building 5', city: 'Dubai', emirate: 'DXB', country: 'AE',
  trn: '100234567800003', legal_id: 'DED-784512', legal_type: 'TL', legal_authority: 'Dubai Department of Economy and Tourism',
  contact_name: 'Fatima Al Mansoori', phone: '+97143334444', email: 'accounts@alnoor.example' };
const buyer: AeParty = { name: 'Gulf Build Contracting LLC', street: 'Plot 22, Mussafah M-10', city: 'Abu Dhabi', emirate: 'AUH', country: 'AE',
  trn: '100765432100003', legal_id: 'CN-1122334', legal_type: 'TL', legal_authority: 'Abu Dhabi Department of Economic Development', email: 'ap@gulfbuild.example' };
const foreign: AeParty = { name: 'Perth Mining Supplies Pty Ltd', street: '10 Hay Street', city: 'Perth', region: 'WA', postal_code: '6000', country: 'AU',
  endpoint: '0235:9900000099', legal_id: 'ACN-123456789', legal_type: 'TL', legal_authority: 'Australian Securities and Investments Commission' };
const payment = { iban: 'AE070331234567890123456', account_name: 'Al Noor Trading LLC', terms: 'Payment within 30 days' };
const base = { uuid: '', issue_date: '2026-11-22', due_date: '2026-12-22', currency: 'AED', seller, buyer, payment };
const uuid = (n: number) => `6f1c2a3b-4d5e-4f60-8a7b-${String(n).padStart(12, '0')}`;

const docs: [string, AeDoc][] = [
  ['standard-tax-invoice', { ...base, kind: 'invoice', number: 'INV-AE-1001', uuid: uuid(1), lines: [
    { description: 'Steel rebar 12mm', quantity: 40, unit_price: 185.5, category: 'S', rate: 5, item_type: 'G', hs_code: '72142000' },
    { description: 'Site delivery and offloading', quantity: 1, unit_price: 650, category: 'S', rate: 5, item_type: 'S', sac_code: '996511' }] }],
  ['zero-rated-export-usd', { ...base, kind: 'invoice', number: 'INV-AE-1002', uuid: uuid(2), currency: 'USD', fx_rate: 3.6725, buyer: foreign,
    flags: { exports: true }, delivery: { street: '10 Hay Street', city: 'Perth', region: 'WA', country: 'AU' }, incoterms: 'CIF', lines: [
    { description: 'Industrial pumps', quantity: 5, unit_price: 2400, category: 'Z', rate: 0, item_type: 'G', hs_code: '84137000' }] }],
  ['reverse-charge', { ...base, kind: 'invoice', number: 'INV-AE-1003', uuid: uuid(3), lines: [
    { description: 'Mobile phones, model X', quantity: 100, unit_price: 950, category: 'AE', rate: 0, item_type: 'G', hs_code: '85171300', goods_type: 'DL8.48.8.2', gtin: '06291041500213' }] }],
  ['exempt-and-standard', { ...base, kind: 'invoice', number: 'INV-AE-1004', uuid: uuid(4), lines: [
    { description: 'Residential apartment lease, December', quantity: 1, unit_price: 9000, category: 'E', rate: 0, item_type: 'S', exemption_code: 'DL8.46.2' },
    { description: 'Building management fee', quantity: 1, unit_price: 500, category: 'S', rate: 5, item_type: 'S' }] }],
  ['credit-note', { ...base, kind: 'credit_note', number: 'CN-AE-0007', uuid: uuid(5), issue_date: '2026-11-25', due_date: null,
    preceding: { number: 'INV-AE-1001', date: '2026-11-22' }, credit_reason: 'DL8.61.1.D', note: 'Two bundles returned', lines: [
    { description: 'Steel rebar 12mm (returned)', quantity: 2, unit_price: 185.5, category: 'S', rate: 5, item_type: 'G', hs_code: '72142000' }] }],
  ['commercial-invoice', { ...base, kind: 'invoice', number: 'COM-AE-0003', uuid: uuid(6), commercial: true,
    seller: { ...seller, trn: null, tin: '1002345678' }, lines: [
    { description: 'Consulting retainer, November', quantity: 1, unit_price: 15000, category: 'O', rate: 0 }] }],
  ['self-billed-invoice', { ...base, kind: 'invoice', number: 'SB-AE-0001', uuid: uuid(7), self_billing: true, lines: [
    { description: 'Scrap metal collected, tonnes', quantity: 3.5, unit_price: 1200, category: 'S', rate: 5, item_type: 'G', hs_code: '72044900' }] }]
];

// The same path the app uses: einvoice.uae_data output -> fromData (credit note split across the invoice's VAT groups)
const dbSeller = { ...seller, endpoint: '0235:1002345678', vat_registered: true, iban: payment.iban, account_name: payment.account_name, payment_terms: null };
const dbBuyer = { ...buyer, endpoint: null, treatment: 'domestic' };
const dbLines = [{ description: 'Office chairs', quantity: 6, unit_price: 420, rate: 5, category: 'S', exemption_code: null, item_type: 'G', hs_code: '94013100' },
  { description: 'Assembly service', quantity: 1, unit_price: 300, rate: 5, category: 'S', exemption_code: null, item_type: 'S' }];
const fromDb: AeData[] = [
  { kind: 'invoice', id: uuid(8), uuid: uuid(8), number: 'INV-AE-1010', issue_date: '2026-11-22', due_date: '2026-12-22', currency: 'AED', fx_rate: 1,
    description: 'Thank you for your order', amount: 2961, tax_amount: 141, preceding: null, credit: null, seller: dbSeller, buyer: dbBuyer, lines: dbLines },
  { kind: 'credit_note', id: uuid(9), uuid: uuid(9), number: 'CN-AE-0010', issue_date: '2026-11-24', due_date: null, currency: 'AED', fx_rate: 1,
    description: null, amount: 2961, tax_amount: 141, preceding: { number: 'INV-AE-1010', date: '2026-11-22' },
    credit: { amount: 441, tax_amount: 21, reason: 'One chair damaged', reason_code: 'DL8.61.1.C' }, seller: dbSeller, buyer: dbBuyer, lines: dbLines }];
for (const d of fromDb) docs.push([`from-db-${d.kind}`, fromData(d)]);

let bad = 0;
for (const [name, d] of docs) {
  const c = check(d);
  if (!c.ok) { bad++; console.log(`CHECK ${name}:`, c.missing.map((m) => m.label).join('; ')); }
  writeFileSync(`${out}/${name}.xml`, build(d).xml);
}
console.log(`${docs.length} files written to ${out}${bad ? `, ${bad} with check gaps` : ''}`);
