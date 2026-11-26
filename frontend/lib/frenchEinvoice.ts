// France e-invoicing reform (migration 1071): Factur-X / CII and UBL invoices with the French mandatory mentions,
// built on lib/en16931.ts (the EN 16931 core every EU format shares). Nothing is duplicated here: the EN 16931 XML
// comes from en16931.buildCii / buildUbl and this file adds what the French rules ask for on top of it:
//   - SIREN of seller and buyer as legal registration (BT-30 / BT-47, scheme 0002), SIRET as seller id (BT-29, 0009)
//   - electronic addresses from the directory (BT-34 / BT-49, scheme 0225)
//   - the operation category as the invoicing framework code (BT-23: B1 goods, S1 services, M1 both, ...)
//   - the option to pay VAT on debits (BT-8 VAT point date code: date of invoice)
//   - the delivery address when it differs from the buyer's (BG-15)
//   - the notes French law requires on every B2B invoice: late-payment penalties (PMD), the EUR 40 recovery
//     indemnity (PMT) and early-payment discount terms (AAB), plus legal form, capital and RCS (BT-33)
// Browser safe; pages/api/einvoice/france.ts builds the same XML to send it through the registered platform.

import { buildCii, buildUbl, check as enCheck, fromData as enFromData, totals as enTotals, type EnCheck, type EnData, type EnDoc, type EnGap } from './en16931';

export type FrCategory = 'goods' | 'services' | 'mixed';
export type FrFormat = 'cii' | 'ubl';
export type FrSize = 'large' | 'mid' | 'small' | 'micro' | 'unknown';

// Dates in force (loi de finances 2024 art. 91, as amended by the loi de finances 2025)
export const FR_DATES = { receive: '2026-09-01', issueLarge: '2026-09-01', issueSmall: '2027-09-01' };
export const issueDate = (size: FrSize) => (size === 'large' || size === 'mid' ? FR_DATES.issueLarge : size === 'unknown' ? null : FR_DATES.issueSmall);
export const SIZES: { id: FrSize; label: string }[] = [
  { id: 'large', label: 'Large company (grande entreprise)' },
  { id: 'mid', label: 'Mid-sized company (ETI)' },
  { id: 'small', label: 'Small or medium company (PME)' },
  { id: 'micro', label: 'Micro-business (TPE / micro-entreprise)' },
  { id: 'unknown', label: 'Not sure yet' }
];

// Cadre de facturation (BT-23). The first letter is the operation category: B goods, S services, M both.
export const PROCESS: { code: string; label: string }[] = [
  { code: 'B1', label: 'Goods: invoice' }, { code: 'S1', label: 'Services: invoice' }, { code: 'M1', label: 'Goods and services: invoice' },
  { code: 'B2', label: 'Goods: invoice already paid' }, { code: 'S2', label: 'Services: invoice already paid' }, { code: 'M2', label: 'Goods and services: invoice already paid' },
  { code: 'S3', label: 'Services: invoice paid through a sub-contracting payment' },
  { code: 'B4', label: 'Goods: final invoice after a deposit' }, { code: 'S4', label: 'Services: final invoice after a deposit' }, { code: 'M4', label: 'Goods and services: final invoice after a deposit' },
  { code: 'S5', label: 'Services: sub-contractor invoice paid directly' }, { code: 'S6', label: 'Services: co-contractor invoice' },
  { code: 'B7', label: 'Goods: VAT already reported (e-reporting)' }, { code: 'S7', label: 'Services: VAT already reported (e-reporting)' }
];
export const processCode = (cat: FrCategory, paid = false) => `${cat === 'goods' ? 'B' : cat === 'services' ? 'S' : 'M'}${paid ? '2' : '1'}`;

// Lifecycle statuses (cycle de vie) reported by the platforms. 200, 210, 212 and 213 are the ones the tax authority receives.
export const LIFECYCLE: Record<string, { status: FrStatus; label: string }> = {
  '200': { status: 'submitted', label: 'Submitted to your platform (déposée)' },
  '201': { status: 'issued', label: 'Issued by the platform (émise)' },
  '202': { status: 'received', label: 'Received by the customer’s platform (reçue)' },
  '203': { status: 'made_available', label: 'Made available to the customer (mise à disposition)' },
  '204': { status: 'in_hand', label: 'Being processed by the customer (prise en charge)' },
  '205': { status: 'approved', label: 'Approved (approuvée)' },
  '206': { status: 'partly_approved', label: 'Partly approved (approuvée partiellement)' },
  '207': { status: 'disputed', label: 'Disputed (en litige)' },
  '208': { status: 'suspended', label: 'Suspended: information missing (suspendue)' },
  '209': { status: 'completed', label: 'Completed (complétée)' },
  '210': { status: 'refused', label: 'Refused by the customer (refusée)' },
  '211': { status: 'payment_sent', label: 'Payment sent (paiement transmis)' },
  '212': { status: 'paid', label: 'Paid (encaissée)' },
  '213': { status: 'rejected', label: 'Rejected by the platform (rejetée)' }
};
export type FrStatus = 'queued' | 'submitted' | 'issued' | 'received' | 'made_available' | 'in_hand' | 'approved' | 'partly_approved' | 'disputed' | 'suspended'
  | 'completed' | 'refused' | 'payment_sent' | 'paid' | 'rejected' | 'failed';

export type FrProfile = {
  siren?: string | null; siret?: string | null; legal_form?: string | null; share_capital?: number | null; rcs_city?: string | null;
  vat_on_debits?: boolean | null; default_category?: FrCategory | null; size?: FrSize | null; electronic_address?: string | null;
  late_penalty?: string | null; early_discount?: string | null; pdp?: string | null; environment?: string | null; format?: FrFormat | null;
};
export type FrBuyer = {
  siren?: string | null; siret?: string | null; electronic_address?: string | null;
  delivery_street?: string | null; delivery_city?: string | null; delivery_postal_code?: string | null; delivery_country?: string | null; is_consumer?: boolean | null;
};
export type FrData = EnData & { id: string; fr: FrProfile | null; fr_buyer: FrBuyer | null; flow?: { id: string; status: string; status_code: string | null } | null };

export type FrDoc = {
  en: EnDoc;
  category: FrCategory; process: string; vat_on_debits: boolean;
  seller: { siren: string | null; siret: string | null; legal_info: string | null };
  buyer: { siren: string | null; siret: string | null; consumer: boolean };
  delivery: { street?: string | null; city?: string | null; postal_code?: string | null; country?: string | null } | null;
  notes: { code: 'PMD' | 'PMT' | 'AAB' | 'TXD'; text: string }[];
};

// ---------- Identifiers ----------

const blank = (v?: string | null) => !v || !String(v).trim();
const digits = (v?: string | null) => (v || '').replace(/[\s.]/g, '');
const luhn = (s: string) => {
  let sum = 0;
  for (let i = 0; i < s.length; i++) {
    let d = Number(s[s.length - 1 - i]);
    if (i % 2 === 1) { d *= 2; if (d > 9) d -= 9; }
    sum += d;
  }
  return sum % 10 === 0;
};
// SIREN: 9 digits with a Luhn check. SIRET: SIREN + 5-digit establishment number, Luhn checked
// (La Poste establishments, SIREN 356000000, are checked by digit sum instead).
export const sirenOk = (v?: string | null) => { const s = digits(v); return /^\d{9}$/.test(s) && luhn(s); };
export const siretOk = (v?: string | null) => {
  const s = digits(v);
  if (!/^\d{14}$/.test(s)) return false;
  if (s.startsWith('356000000')) return s.split('').reduce((a, c) => a + Number(c), 0) % 5 === 0;
  return luhn(s);
};
// French VAT number: FR + 2-character key + SIREN; the numeric key is (12 + 3 x (SIREN mod 97)) mod 97
export const frVatOk = (v?: string | null) => {
  const s = (v || '').replace(/\s/g, '').toUpperCase();
  const m = /^FR([0-9A-HJ-NP-Z]{2})(\d{9})$/.exec(s);
  if (!m) return false;
  if (!/^\d{2}$/.test(m[1])) return sirenOk(m[2]);
  return Number(m[1]) === (12 + 3 * (Number(m[2]) % 97)) % 97;
};
export const vatFromSiren = (siren: string) => `FR${String((12 + 3 * (Number(siren) % 97)) % 97).padStart(2, '0')}${siren}`;
// The directory address of a company: scheme 0225 (French directory), the SIREN or SIREN_suffix
export const addressFromSiren = (siren?: string | null) => (sirenOk(siren) ? `0225:${digits(siren)}` : null);

// ---------- From the database ----------

const DEFAULT_PMD = 'Pénalités de retard : trois fois le taux d’intérêt légal, exigibles dès le lendemain de la date d’échéance.';
const DEFAULT_PMT = 'Indemnité forfaitaire pour frais de recouvrement en cas de retard de paiement : 40 €.';
const DEFAULT_AAB = 'Pas d’escompte pour paiement anticipé.';

export function fromData(data: FrData, extra?: { buyer_reference?: string; order_reference?: string }): FrDoc {
  const p = data.fr || {};
  const fb = data.fr_buyer || {};
  const sellerSiren = digits(p.siren) || (data.seller.vat_id && /^FR..\d{9}$/i.test(data.seller.vat_id) ? data.seller.vat_id.slice(-9) : '') || null;
  const buyerVat = (data.buyer.vat_id || '').replace(/\s/g, '').toUpperCase();
  const buyerCountry = (data.buyer.country || 'FR').toUpperCase();
  const buyerSiren = digits(fb.siren) || (buyerCountry === 'FR' && /^FR..\d{9}$/.test(buyerVat) ? buyerVat.slice(-9) : '') || null;
  const en = enFromData({ ...data, buyer: { ...data.buyer, country: buyerCountry } }, extra);
  // The French rules want the SIREN as legal registration and the directory address as electronic address
  en.seller = { ...en.seller, legal_id: sellerSiren || en.seller.legal_id, endpoint_id: blank(p.electronic_address) ? (addressFromSiren(sellerSiren) || en.seller.endpoint_id) : p.electronic_address };
  en.buyer = { ...en.buyer, legal_id: buyerSiren || en.buyer.legal_id,
    endpoint_id: blank(fb.electronic_address) ? (addressFromSiren(buyerSiren) || en.buyer.endpoint_id) : fb.electronic_address };
  const category: FrCategory = (p.default_category as FrCategory) || 'services';
  const delivery = !blank(fb.delivery_street) || !blank(fb.delivery_city)
    ? { street: fb.delivery_street, city: fb.delivery_city, postal_code: fb.delivery_postal_code, country: (fb.delivery_country || buyerCountry).toUpperCase() } : null;
  const legal = [p.legal_form, p.share_capital ? `au capital de ${Number(p.share_capital).toLocaleString('fr-FR', { minimumFractionDigits: 2, maximumFractionDigits: 2 })} €` : null,
    p.rcs_city && sellerSiren ? `RCS ${p.rcs_city} ${sellerSiren.replace(/(\d{3})(\d{3})(\d{3})/, '$1 $2 $3')}` : null].filter(Boolean).join(', ');
  return {
    en, category, process: processCode(category), vat_on_debits: !!p.vat_on_debits,
    seller: { siren: sellerSiren, siret: digits(p.siret) || null, legal_info: legal || null },
    buyer: { siren: buyerSiren, siret: digits(fb.siret) || null, consumer: !!fb.is_consumer },
    delivery,
    notes: data.kind === 'credit_note' ? [] : [
      { code: 'PMD', text: p.late_penalty || DEFAULT_PMD },
      { code: 'PMT', text: DEFAULT_PMT },
      { code: 'AAB', text: p.early_discount || DEFAULT_AAB }
    ]
  };
}

// ---------- What is missing ----------

export function check(doc: FrDoc, format: FrFormat = 'cii'): EnCheck & { reporting: boolean } {
  // EN 16931 core checks first (the ZUGFeRD set: no Peppol or XRechnung extras)
  const base = enCheck(doc.en, 'zugferd');
  const missing: EnGap[] = base.missing.filter((m) => !(m.who === 'seller' && m.field === 'legal_id'));
  const warnings = [...base.warnings.filter((w) => !/XRechnung/.test(w))];
  const need = (cond: boolean, who: EnGap['who'], field: string, label: string) => { if (cond) missing.push({ who, field, label }); };
  const s = doc.en.seller, b = doc.en.buyer;
  const buyerFr = (b.country || 'FR').toUpperCase() === 'FR';
  const reporting = doc.buyer.consumer || !buyerFr;

  need(!sirenOk(doc.seller.siren), 'seller', 'siren', blank(doc.seller.siren) ? 'Your SIREN (9 digits)' : 'Your SIREN is not valid. Check the 9 digits');
  need(!blank(doc.seller.siret) && !siretOk(doc.seller.siret), 'seller', 'siret', 'Your SIRET is not valid (14 digits, starting with the SIREN)');
  need(!blank(doc.seller.siret) && sirenOk(doc.seller.siren) && !String(doc.seller.siret).startsWith(String(doc.seller.siren)), 'seller', 'siret', 'Your SIRET must start with your SIREN');
  need(blank(s.vat_id), 'seller', 'vat_id', 'Your French VAT number (FR + 2 characters + SIREN)');
  need(!blank(s.vat_id) && String(s.vat_id).toUpperCase().startsWith('FR') && !frVatOk(s.vat_id), 'seller', 'vat_id', 'Your French VAT number does not match its key. Check it');
  need(!blank(s.vat_id) && frVatOk(s.vat_id) && sirenOk(doc.seller.siren) && !String(s.vat_id).replace(/\s/g, '').endsWith(String(doc.seller.siren)), 'seller', 'vat_id', 'Your VAT number must end with your SIREN');
  need(blank(s.endpoint_id), 'seller', 'electronic_address', 'Your electronic address from the directory (made from your SIREN)');
  need(blank(doc.seller.legal_info), 'seller', 'legal_form', 'Your legal form, share capital and RCS city (French commercial code)');

  if (doc.buyer.consumer) {
    warnings.push('Sales to private customers are not e-invoiced: they are reported to the tax authority through your platform (e-reporting).');
  } else if (buyerFr) {
    need(!sirenOk(doc.buyer.siren), 'buyer', 'siren', blank(doc.buyer.siren) ? 'The customer’s SIREN (9 digits)' : 'The customer’s SIREN is not valid');
    need(blank(b.endpoint_id), 'buyer', 'electronic_address', 'The customer’s electronic address (made from their SIREN)');
    need(blank(b.street) || blank(b.city) || blank(b.postal_code), 'buyer', 'street', 'The customer’s full billing address');
    need(!blank(b.vat_id) && String(b.vat_id).toUpperCase().startsWith('FR') && !frVatOk(b.vat_id), 'buyer', 'vat_id', 'The customer’s French VAT number does not match its key');
  } else {
    warnings.push('Customer abroad: e-invoicing is optional, but the sale must be reported (e-reporting) through your platform.');
  }
  if (doc.delivery) need(blank(doc.delivery.city) || blank(doc.delivery.country), 'buyer', 'delivery_city', 'The delivery town and country');
  if (doc.en.kind === 'credit_note') need(!doc.en.preceding, 'document', 'preceding', 'The invoice this credit note corrects');
  need(doc.en.number.length > 35, 'document', 'number', 'The invoice number can be at most 35 characters');
  need(!/^[A-Za-z0-9\-+_/]+$/.test(doc.en.number), 'document', 'number', 'The invoice number can only use letters, digits and - + _ /');
  if (doc.en.kind === 'invoice') need(blank(doc.en.due_date), 'document', 'due_date', 'The payment due date');
  const t = enTotals(doc.en);
  if (doc.vat_on_debits && doc.category === 'goods') warnings.push('VAT on debits is an option for services. Goods already pay VAT on delivery.');
  if (t.tax === 0 && doc.en.lines.every((l) => l.category === 'S')) warnings.push('No VAT on the invoice. Check the tax rates on its lines.');
  if (format === 'ubl') warnings.push('Factur-X / CII is the format most French platforms and customers expect; UBL is accepted too.');
  const seen = new Set<string>();
  const unique = missing.filter((m) => { const k = `${m.who}.${m.field}`; if (seen.has(k)) return false; seen.add(k); return true; });
  return { ok: unique.length === 0 && base.ok === (base.missing.length === 0) && !reportingOnlyBlocks(doc), missing: unique, warnings, reporting };
}
// A consumer sale has no e-invoice to send: it is not an error, but it cannot go through the e-invoice path
const reportingOnlyBlocks = (doc: FrDoc) => doc.buyer.consumer;

// ---------- XML ----------

const esc = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
const replaceIn = (xml: string, open: string, close: string, fn: (block: string) => string) => {
  const a = xml.indexOf(open); if (a < 0) return xml;
  const b = xml.indexOf(close, a); if (b < 0) return xml;
  return xml.slice(0, a) + fn(xml.slice(a, b + close.length)) + xml.slice(b + close.length);
};
// Indentation of the line an anchor sits on
const indentAt = (xml: string, i: number) => { const ls = xml.lastIndexOf('\n', i) + 1; return xml.slice(ls, i).match(/^\s*/)?.[0] || ''; };
const insertBefore = (xml: string, anchor: string, text: (pad: string) => string) => {
  const i = xml.indexOf(anchor); if (i < 0) return xml;
  const pad = indentAt(xml, i);
  return xml.slice(0, i) + text(pad).split('\n').join(`\n${pad}`) + `\n${pad}` + xml.slice(i);
};

function frenchCii(doc: FrDoc): string {
  let xml = buildCii(doc.en);
  // BT-23 cadre de facturation
  xml = insertBefore(xml, '<ram:GuidelineSpecifiedDocumentContextParameter>',
    () => `<ram:BusinessProcessSpecifiedDocumentContextParameter>\n  <ram:ID>${doc.process}</ram:ID>\n</ram:BusinessProcessSpecifiedDocumentContextParameter>`);
  // BT-21/22 notes with their subject codes
  for (const n of doc.notes) {
    xml = insertBefore(xml, '</rsm:ExchangedDocument>', () => `  <ram:IncludedNote>\n    <ram:Content>${esc(n.text)}</ram:Content>\n    <ram:SubjectCode>${n.code}</ram:SubjectCode>\n  </ram:IncludedNote>`).replace(/\n(\s*)  <ram:IncludedNote>/g, '\n$1<ram:IncludedNote>');
  }
  // Seller: SIRET (BT-29), legal information (BT-33), SIREN scheme (BT-30)
  xml = replaceIn(xml, '<ram:SellerTradeParty>', '</ram:SellerTradeParty>', (blk) => {
    let out = blk;
    if (doc.seller.siret) out = insertBefore(out, '<ram:Name>', () => `<ram:GlobalID schemeID="0009">${doc.seller.siret}</ram:GlobalID>`);
    if (doc.seller.legal_info) out = out.replace(/(<ram:Name>[^<]*<\/ram:Name>)(\s*)/, (_m, nm, sp) => `${nm}${sp}<ram:Description>${esc(doc.seller.legal_info!)}</ram:Description>${sp}`);
    if (doc.seller.siren) out = out.replace(/<ram:SpecifiedLegalOrganization>(\s*)<ram:ID>/, '<ram:SpecifiedLegalOrganization>$1<ram:ID schemeID="0002">');
    return out;
  });
  xml = replaceIn(xml, '<ram:BuyerTradeParty>', '</ram:BuyerTradeParty>', (blk) => (doc.buyer.siren
    ? blk.replace(/<ram:SpecifiedLegalOrganization>(\s*)<ram:ID>/, '<ram:SpecifiedLegalOrganization>$1<ram:ID schemeID="0002">') : blk));
  // BG-15 delivery address, when it differs from the buyer's
  if (doc.delivery && !xml.includes('<ram:ShipToTradeParty>')) {
    const d = doc.delivery;
    const ship = ['<ram:ShipToTradeParty>', '  <ram:PostalTradeAddress>',
      d.postal_code ? `    <ram:PostcodeCode>${esc(d.postal_code)}</ram:PostcodeCode>` : '', d.street ? `    <ram:LineOne>${esc(d.street)}</ram:LineOne>` : '',
      d.city ? `    <ram:CityName>${esc(d.city)}</ram:CityName>` : '', `    <ram:CountryID>${esc(d.country || 'FR')}</ram:CountryID>`,
      '  </ram:PostalTradeAddress>', '</ram:ShipToTradeParty>'].filter(Boolean).join('\n');
    if (xml.includes('<ram:ApplicableHeaderTradeDelivery/>')) {
      const i = xml.indexOf('<ram:ApplicableHeaderTradeDelivery/>'); const pad = indentAt(xml, i);
      xml = xml.replace('<ram:ApplicableHeaderTradeDelivery/>', `<ram:ApplicableHeaderTradeDelivery>\n${pad}  ${ship.split('\n').join(`\n${pad}  `)}\n${pad}</ram:ApplicableHeaderTradeDelivery>`);
    } else {
      xml = xml.replace(/<ram:ApplicableHeaderTradeDelivery>(\s*)/, (_m, sp) => `<ram:ApplicableHeaderTradeDelivery>${sp}${ship.split('\n').join(sp)}${sp}`);
    }
  }
  // BT-8: VAT due on the invoice date (option pour le paiement de la taxe d'après les débits). CII code 5.
  if (doc.vat_on_debits) {
    xml = replaceIn(xml, '<ram:ApplicableHeaderTradeSettlement>', '</ram:ApplicableHeaderTradeSettlement>', (blk) =>
      blk.replace(/(<ram:ApplicableTradeTax>[\s\S]*?)(\s*)(<ram:RateApplicablePercent>|<\/ram:ApplicableTradeTax>)/g, (_m, body, sp, end) =>
        `${body}${sp}<ram:DueDateTypeCode>5</ram:DueDateTypeCode>${sp}${end}`));
  }
  return xml;
}

function frenchUbl(doc: FrDoc): string {
  // Peppol-style UBL with the EN 16931 customization and the French framework code as profile
  let xml = buildUbl(doc.en, 'peppol')
    .replace(/<cbc:CustomizationID>[^<]*<\/cbc:CustomizationID>/, '<cbc:CustomizationID>urn:cen.eu:en16931:2017</cbc:CustomizationID>')
    .replace(/<cbc:ProfileID>[^<]*<\/cbc:ProfileID>/, `<cbc:ProfileID>${doc.process}</cbc:ProfileID>`);
  for (const n of doc.notes) xml = insertBefore(xml, '<cbc:DocumentCurrencyCode>', () => `<cbc:Note>#${n.code}#${esc(n.text)}</cbc:Note>`);
  if (doc.vat_on_debits) {
    // BT-8 in UBL: InvoicePeriod/DescriptionCode 3 (invoice document issue date), after the currency / buyer reference
    const anchor = xml.includes('<cac:OrderReference>') ? '<cac:OrderReference>' : xml.includes('<cac:BillingReference>') ? '<cac:BillingReference>' : '<cac:AccountingSupplierParty>';
    xml = insertBefore(xml, anchor, () => '<cac:InvoicePeriod>\n  <cbc:DescriptionCode>3</cbc:DescriptionCode>\n</cac:InvoicePeriod>');
  }
  xml = replaceIn(xml, '<cac:AccountingSupplierParty>', '</cac:AccountingSupplierParty>', (blk) => {
    let out = blk;
    if (doc.seller.siret) out = insertBefore(out, '<cac:PartyName>', () => `<cac:PartyIdentification>\n  <cbc:ID schemeID="0009">${doc.seller.siret}</cbc:ID>\n</cac:PartyIdentification>`);
    if (doc.seller.siren) out = out.replace(/(<cac:PartyLegalEntity>\s*<cbc:RegistrationName>[^<]*<\/cbc:RegistrationName>\s*)<cbc:CompanyID>/, '$1<cbc:CompanyID schemeID="0002">');
    if (doc.seller.legal_info) out = out.replace(/(<cac:PartyLegalEntity>[\s\S]*?)(\s*)(<\/cac:PartyLegalEntity>)/, (_m, body, sp, end) => `${body}${sp}  <cbc:CompanyLegalForm>${esc(doc.seller.legal_info!)}</cbc:CompanyLegalForm>${sp}${end}`);
    return out;
  });
  xml = replaceIn(xml, '<cac:AccountingCustomerParty>', '</cac:AccountingCustomerParty>', (blk) => (doc.buyer.siren
    ? blk.replace(/(<cac:PartyLegalEntity>\s*<cbc:RegistrationName>[^<]*<\/cbc:RegistrationName>\s*)<cbc:CompanyID>/, '$1<cbc:CompanyID schemeID="0002">') : blk));
  if (doc.delivery && !xml.includes('<cac:DeliveryLocation>')) {
    const d = doc.delivery;
    const loc = ['<cac:DeliveryLocation>', '  <cac:Address>', d.street ? `    <cbc:StreetName>${esc(d.street)}</cbc:StreetName>` : '', d.city ? `    <cbc:CityName>${esc(d.city)}</cbc:CityName>` : '',
      d.postal_code ? `    <cbc:PostalZone>${esc(d.postal_code)}</cbc:PostalZone>` : '', `    <cac:Country>\n      <cbc:IdentificationCode>${esc(d.country || 'FR')}</cbc:IdentificationCode>\n    </cac:Country>`,
      '  </cac:Address>', '</cac:DeliveryLocation>'].filter(Boolean).join('\n');
    if (xml.includes('<cac:Delivery>')) xml = xml.replace(/(<cac:Delivery>[\s\S]*?)(\s*)(<\/cac:Delivery>)/, (_m, body, sp, end) => `${body}${sp}  ${loc.split('\n').join(`${sp}  `)}${sp}${end}`);
    else xml = insertBefore(xml, '<cac:PaymentMeans>', () => `<cac:Delivery>\n  ${loc.split('\n').join('\n  ')}\n</cac:Delivery>`);
  }
  return xml;
}

export function build(doc: FrDoc, format: FrFormat = 'cii'): { xml: string; filename: string } {
  const xml = format === 'ubl' ? frenchUbl(doc) : frenchCii(doc);
  const safe = doc.en.number.replace(/[^A-Za-z0-9._-]+/g, '-');
  return { xml, filename: `${safe}-${format === 'ubl' ? 'ubl' : 'facturx'}.xml` };
}
