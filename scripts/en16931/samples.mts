import { writeFileSync } from 'node:fs';
import { build, check, fromData, type EnData, type EnFormat } from '../../frontend/lib/en16931.ts';

const seller = { name: 'Muster Maschinenbau GmbH', street: 'Hauptstraße 12', city: 'Berlin', postal_code: '10115', country: 'DE',
  vat_id: 'DE123456789', tax_number: '30/123/45678', contact_name: 'Anna Schmidt', phone: '+49 30 1234567', email: 'rechnung@muster-maschinenbau.de',
  endpoint_id: '9930:DE123456789', iban: 'DE89370400440532013000', bic: 'COBADEFFXXX', account_name: 'Muster Maschinenbau GmbH' };
const beSeller = { name: 'Atelier Dupont SRL', street: 'Rue de la Loi 16', city: 'Bruxelles', postal_code: '1000', country: 'BE', vat_id: 'BE0123456749',
  contact_name: 'Marie Dupont', phone: '+32 2 123 45 67', email: 'factures@atelier-dupont.be', endpoint_id: '0208:0123456749', iban: 'BE68539007547034', bic: 'GEBABEBB' };
const deBuyer = { name: 'Beispiel Handel AG', street: 'Marktplatz 3', city: 'München', postal_code: '80331', country: 'DE', vat_id: 'DE987654321',
  email: 'einkauf@beispiel-handel.de', endpoint_id: '9930:DE987654321', buyer_reference: '04011000-12345-34' };
const beBuyer = { name: 'Brouwerij Janssens NV', street: 'Kerkstraat 5', city: 'Gent', postal_code: '9000', country: 'BE', vat_id: 'BE0987654394',
  email: 'ap@janssens.be', endpoint_id: '0208:0987654394', buyer_reference: 'PO-2026-118' };

const base = { due_date: '2026-12-22', currency: 'EUR', description: 'Thank you for your order.', preceding: null, credit: null };
const samples: { name: string; data: EnData; formats: EnFormat[] }[] = [
  { name: 'standard', formats: ['xrechnung', 'zugferd', 'peppol'], data: { ...base, kind: 'invoice', number: 'INV-2026-0042', issue_date: '2026-11-22',
    amount: 1475.48, tax_amount: 225.50, seller, buyer: deBuyer, lines: [
      { description: 'Spindle bearing type A', quantity: 4, unit_price: 212.5, rate: 19, category: 'S', exemption_code: null, exemption_reason: null },
      { description: 'Technical manual (print)', quantity: 2, unit_price: 49.99, rate: 7, category: 'S', exemption_code: null, exemption_reason: null },
      { description: 'Service call, 2.5 hours', quantity: 2.5, unit_price: 120, rate: 19, category: 'S', exemption_code: null, exemption_reason: null }] } },
  { name: 'reverse-charge', formats: ['xrechnung', 'zugferd', 'peppol'], data: { ...base, kind: 'invoice', number: 'INV-2026-0043', issue_date: '2026-11-22',
    amount: 2400, tax_amount: 0, seller, buyer: { ...beBuyer, vat_treatment: 'reverse_charge' }, lines: [
      { description: 'Installation and commissioning service', quantity: 3, unit_price: 800, rate: 0, category: 'Z', exemption_code: null, exemption_reason: null }] } },
  { name: 'intra-eu', formats: ['xrechnung', 'zugferd', 'peppol'], data: { ...base, kind: 'invoice', number: 'INV-2026-0044', issue_date: '2026-11-22',
    amount: 5100, tax_amount: 0, seller, buyer: { ...beBuyer, vat_treatment: 'intra_eu' }, lines: [
      { description: 'CNC milling head', quantity: 1, unit_price: 5100, rate: 0, category: 'Z', exemption_code: null, exemption_reason: null }] } },
  { name: 'credit-note', formats: ['xrechnung', 'zugferd', 'peppol'], data: { ...base, kind: 'credit_note', number: 'CN-2026-0007', issue_date: '2026-11-25', due_date: null,
    amount: 1475.48, tax_amount: 225.50, preceding: { number: 'INV-2026-0042', date: '2026-11-22' }, credit: { amount: 252.88, tax_amount: 40.38, reason: 'One bearing returned' },
    seller, buyer: deBuyer, lines: [
      { description: 'Spindle bearing type A', quantity: 4, unit_price: 212.5, rate: 19, category: 'S', exemption_code: null, exemption_reason: null }] } },
  { name: 'belgium', formats: ['peppol', 'zugferd'], data: { ...base, kind: 'invoice', number: 'F2026-118', issue_date: '2026-11-22',
    amount: 1512.5, tax_amount: 262.5, seller: beSeller, buyer: beBuyer, lines: [
      { description: 'Label design', quantity: 1, unit_price: 1250, rate: 21, category: 'S', exemption_code: null, exemption_reason: null }] } },
  { name: 'exempt-taxnumber', formats: ['xrechnung', 'zugferd'], data: { ...base, kind: 'invoice', number: 'INV-2026-0045', issue_date: '2026-11-22',
    amount: 1190 + 300, tax_amount: 190, seller: { ...seller, vat_id: null, endpoint_id: null, legal_id: 'HRB 12345 B' }, buyer: { ...deBuyer, endpoint_id: null }, lines: [
      { description: 'Machine maintenance', quantity: 1, unit_price: 1000, rate: null, category: null, exemption_code: null, exemption_reason: null },
      { description: 'Training course (exempt education)', quantity: 1, unit_price: 300, rate: 0, category: 'E', exemption_code: 'VATEX-EU-132-1I', exemption_reason: 'Exempt under section 4 no. 21 UStG' }] } },
  { name: 'credit-multirate', formats: ['xrechnung', 'peppol', 'zugferd'], data: { ...base, kind: 'credit_note', number: 'CN-2026-0008', issue_date: '2026-11-26', due_date: null,
    amount: 1475.48, tax_amount: 225.50, preceding: { number: 'INV-2026-0042', date: '2026-11-22' }, credit: { amount: 147.55, tax_amount: 22.55, reason: '10% goodwill discount' },
    seller, buyer: deBuyer, lines: [
      { description: 'Spindle bearing type A', quantity: 4, unit_price: 212.5, rate: 19, category: 'S', exemption_code: null, exemption_reason: null },
      { description: 'Technical manual (print)', quantity: 2, unit_price: 49.99, rate: 7, category: 'S', exemption_code: null, exemption_reason: null },
      { description: 'Service call, 2.5 hours', quantity: 2.5, unit_price: 120, rate: 19, category: 'S', exemption_code: null, exemption_reason: null }] } },
];
for (const s of samples) for (const f of s.formats) {
  const doc = fromData(s.data);
  const c = check(doc, f);
  const { xml } = build(doc, f);
  writeFileSync(`${process.argv[2] || 'out'}/${s.name}-${f}.xml`, xml);
  console.log(`${s.name}-${f}: precheck ${c.ok ? 'ok' : 'MISSING ' + c.missing.map((m) => m.label).join('; ')}${c.warnings.length ? ' | warn ' + c.warnings.join('; ') : ''}`);
}
