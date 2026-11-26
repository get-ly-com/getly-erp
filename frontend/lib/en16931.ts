// EN 16931 e-invoices for Europe (migration 990): XRechnung UBL (Germany), Peppol BIS Billing 3.0 UBL (Belgium and
// every Peppol country) and ZUGFeRD / Factur-X in the EN 16931 profile (CII XML). Invoices (type 380) and credit
// notes (type 381). Browser safe and self-contained (no imports), so the validation script can run it in Node.
//
// Versions this follows (checked 2026-11-22 against the official release pages):
//   XRechnung 3.0.2, KoSIT validator configuration 2026-08-31 and XRechnung Schematron 2.6.0
//   EN 16931 validation artefacts 1.3.17 (CEN/TC 434, ConnectingEurope/eInvoicing-EN16931)
//   Peppol BIS Billing 3.0.22 (OpenPEPPOL/peppol-bis-invoice-3)
//   ZUGFeRD 2.5.2 / Factur-X 1.09.2, EN 16931 profile (guideline id urn:cen.eu:en16931:2017), CII D16B
// The XML is checked against those rule sets by scripts/en16931-validate (see the file header there).

export type EnFormat = 'xrechnung' | 'peppol' | 'zugferd';
export type EnCategory = 'S' | 'Z' | 'E' | 'AE' | 'K' | 'G' | 'O';

export type EnParty = {
  name: string; trading_name?: string | null;
  street?: string | null; city?: string | null; postal_code?: string | null; country?: string | null;
  vat_id?: string | null; tax_number?: string | null; legal_id?: string | null;
  endpoint_id?: string | null; endpoint_scheme?: string | null;
  contact_name?: string | null; phone?: string | null; email?: string | null;
};

export type EnLine = {
  description: string; quantity: number; unit_price: number;
  category: EnCategory; rate: number; exemption_code?: string | null; exemption_reason?: string | null;
};

export type EnDoc = {
  kind: 'invoice' | 'credit_note';
  number: string; issue_date: string; due_date?: string | null; delivery_date?: string | null;
  currency: string; buyer_reference?: string | null; order_reference?: string | null; note?: string | null;
  preceding?: { number: string; date: string } | null;
  seller: EnParty; buyer: EnParty; lines: EnLine[];
  payment: { iban?: string | null; bic?: string | null; account_name?: string | null; terms?: string | null };
  // What the ERP says the document totals. Used only to warn when per-rate rounding differs by a cent or two.
  stated_total?: number | null;
};

export const FORMATS: { id: EnFormat; label: string; file: string; detail: string }[] = [
  { id: 'xrechnung', label: 'XRechnung (Germany)', file: 'xrechnung', detail: 'UBL XML for German businesses and public buyers. Version 3.0.2.' },
  { id: 'zugferd', label: 'ZUGFeRD / Factur-X XML', file: 'zugferd', detail: 'CII XML in the EN 16931 profile. Accepted in Germany and France.' },
  { id: 'peppol', label: 'Peppol BIS Billing 3.0', file: 'peppol', detail: 'UBL XML for Belgium and every Peppol country. Version 3.0.' }
];

export const CATEGORY_LABEL: Record<EnCategory, string> = {
  S: 'Standard rate', Z: 'Zero rate', E: 'Exempt', AE: 'Reverse charge', K: 'Intra-EU supply', G: 'Export outside the EU', O: 'Outside the scope of VAT'
};

const EXEMPTION_DEFAULT: Partial<Record<EnCategory, { code: string; text: string }>> = {
  AE: { code: 'VATEX-EU-AE', text: 'Reverse charge' },
  K: { code: 'VATEX-EU-IC', text: 'Intra-Community supply' },
  G: { code: 'VATEX-EU-G', text: 'Export outside the EU' },
  O: { code: 'VATEX-EU-O', text: 'Not subject to VAT' }
};

const XRECHNUNG_ID = 'urn:cen.eu:en16931:2017#compliant#urn:xeinkauf.de:kosit:xrechnung_3.0';
const PEPPOL_ID = 'urn:cen.eu:en16931:2017#compliant#urn:fdc:peppol.eu:2017:poacc:billing:3.0';
const PEPPOL_PROFILE = 'urn:fdc:peppol.eu:2017:poacc:billing:01:1.0';
const EN_ID = 'urn:cen.eu:en16931:2017';

// ---------- Numbers ----------

const r2 = (n: number) => (Math.sign(n) * Math.round(Math.abs(n) * 100 + 1e-9)) / 100;
const amt = (n: number) => r2(n).toFixed(2);
const num = (n: number, max = 4) => {
  const s = (Math.round(n * 10 ** max) / 10 ** max).toFixed(max).replace(/\.?0+$/, '');
  return s === '-0' ? '0' : s;
};

// Prices are never negative in EN 16931 (BR-27): a negative price becomes a negative quantity
const normLine = (l: EnLine) => (l.unit_price < 0 ? { ...l, quantity: -l.quantity, unit_price: -l.unit_price } : l);
export const lineNet = (l: EnLine) => r2(l.quantity * l.unit_price);

export type EnTotals = {
  groups: { category: EnCategory; rate: number; base: number; tax: number; code?: string | null; reason?: string | null }[];
  lines: number; tax: number; gross: number; payable: number; rounding: number;
};

export function totals(doc: EnDoc): EnTotals {
  const map = new Map<string, EnTotals['groups'][number]>();
  for (const raw of doc.lines) {
    const l = normLine(raw);
    const rate = l.category === 'S' ? l.rate : 0;
    const key = `${l.category}|${rate}`;
    const g = map.get(key) || { category: l.category, rate, base: 0, tax: 0, code: null, reason: null };
    g.base = r2(g.base + lineNet(l));
    if (!g.code && !g.reason) {
      const d = EXEMPTION_DEFAULT[l.category];
      g.code = l.exemption_code || d?.code || null;
      g.reason = l.exemption_reason || d?.text || null;
    }
    map.set(key, g);
  }
  const groups = Array.from(map.values()).map((g) => ({ ...g, tax: r2(g.base * g.rate / 100) }));
  const lines = r2(groups.reduce((s, g) => s + g.base, 0));
  const tax = r2(groups.reduce((s, g) => s + g.tax, 0));
  const gross = r2(lines + tax);
  return { groups, lines, tax, gross, payable: gross, rounding: 0 };
}

// ---------- What is missing ----------

export type EnGap = { field: string; who: 'seller' | 'buyer' | 'document'; label: string };
export type EnCheck = { ok: boolean; missing: EnGap[]; warnings: string[] };

const blank = (v?: string | null) => !v || !String(v).trim();
const EU = new Set(['AT', 'BE', 'BG', 'CY', 'CZ', 'DE', 'DK', 'EE', 'ES', 'FI', 'FR', 'GR', 'HR', 'HU', 'IE', 'IT', 'LT', 'LU', 'LV', 'MT', 'NL', 'PL', 'PT', 'RO', 'SE', 'SI', 'SK']);
// VAT ids start with the country prefix; Greece uses EL
const vatOk = (v: string) => /^[A-Z]{2}[A-Z0-9+*.]{2,13}$/.test(v.replace(/\s/g, '').toUpperCase());
export const ibanOk = (v: string) => {
  const s = v.replace(/\s/g, '').toUpperCase();
  if (!/^[A-Z]{2}\d{2}[A-Z0-9]{10,30}$/.test(s)) return false;
  const moved = (s.slice(4) + s.slice(0, 4)).replace(/[A-Z]/g, (c) => String(c.charCodeAt(0) - 55));
  let rest = 0;
  for (const d of moved) rest = (rest * 10 + Number(d)) % 97;
  return rest === 1;
};
// Peppol participant ids are "scheme:value", for example 0208:0123456789 (Belgian enterprise number)
export const splitEndpoint = (v?: string | null): { scheme: string; id: string } | null => {
  const m = /^\s*(\d{4}|EM)\s*:\s*(.+?)\s*$/i.exec(v || '');
  return m ? { scheme: m[1].toUpperCase(), id: m[2] } : null;
};

// Belgian enterprise numbers (Peppol scheme 0208, and BE VAT numbers): 10 digits, the last two are 97 minus the
// first eight modulo 97 (Peppol rule PEPPOL-COMMON-R043)
export const beEnterpriseOk = (v: string) => {
  const s = v.replace(/[\s.]/g, '').replace(/^BE/i, '');
  return /^[01]\d{9}$/.test(s) && 97 - (Number(s.slice(0, 8)) % 97) === Number(s.slice(8));
};

export function endpointOf(p: EnParty, format: EnFormat): { scheme: string; id: string } | null {
  if (!blank(p.endpoint_id)) {
    const joined = splitEndpoint(p.endpoint_id);
    if (joined) return joined;
    if (!blank(p.endpoint_scheme)) return { scheme: String(p.endpoint_scheme).toUpperCase(), id: String(p.endpoint_id).trim() };
  }
  // XRechnung accepts an email address as the electronic address (scheme EM)
  if (format !== 'peppol' && !blank(p.email)) return { scheme: 'EM', id: String(p.email).trim() };
  return null;
}

export function check(doc: EnDoc, format: EnFormat): EnCheck {
  const missing: EnGap[] = [];
  const warnings: string[] = [];
  const need = (cond: boolean, who: EnGap['who'], field: string, label: string) => { if (cond) missing.push({ who, field, label }); };
  const s = doc.seller, b = doc.buyer;
  const cats = new Set(doc.lines.map((l) => l.category));
  const taxed = Array.from(cats).some((c) => c !== 'O');

  need(blank(s.name), 'seller', 'name', 'Your registered company name');
  need(blank(s.country), 'seller', 'country', 'Your country');
  need(blank(s.city), 'seller', 'city', 'Your city');
  need(blank(s.postal_code), 'seller', 'postal_code', 'Your postal code');
  need(blank(s.street), 'seller', 'street', 'Your street address');
  need(taxed && blank(s.vat_id) && blank(s.tax_number), 'seller', 'vat_id', 'Your VAT number (for example DE123456789) or your tax number');
  // BR-CO-26: the buyer must be able to identify the seller by VAT number or registration number
  need(blank(s.vat_id) && blank(s.legal_id), 'seller', 'legal_id', 'Your company registration number (for example HRB 12345) or your VAT number');
  if (!blank(s.vat_id) && !vatOk(String(s.vat_id))) need(true, 'seller', 'vat_id', 'Your VAT number must start with the country letters, for example DE123456789');
  need(blank(b.name), 'buyer', 'name', 'The customer’s name');
  need(blank(b.country), 'buyer', 'country', 'The customer’s country');
  if ((cats.has('AE') || cats.has('K')) && blank(b.vat_id)) need(true, 'buyer', 'vat_id', 'The customer’s VAT number (needed for reverse charge and intra-EU supplies)');
  if (!blank(b.vat_id) && !vatOk(String(b.vat_id))) need(true, 'buyer', 'vat_id', 'The customer’s VAT number must start with the country letters, for example BE0123456789');
  if (cats.has('O') && cats.size > 1) warnings.push('Lines outside the scope of VAT cannot be mixed with taxed lines in one e-invoice. Put them on a separate invoice.');
  if (doc.lines.length === 0) need(true, 'document', 'lines', 'At least one line');
  if (!blank(doc.payment.iban) && !ibanOk(String(doc.payment.iban))) need(true, 'seller', 'iban', 'Your IBAN is not a valid IBAN. Check it for typing mistakes');

  if (format === 'xrechnung') {
    need(blank(s.contact_name), 'seller', 'contact_name', 'A contact person at your company');
    need(blank(s.phone) || (String(s.phone).match(/\d/g) || []).length < 3, 'seller', 'phone', 'Your contact phone number');
    need(blank(s.email), 'seller', 'email', 'Your contact email address');
    need(blank(b.city), 'buyer', 'city', 'The customer’s city');
    need(blank(b.postal_code), 'buyer', 'postal_code', 'The customer’s postal code');
    need(blank(doc.buyer_reference), 'buyer', 'buyer_reference', 'Buyer reference: the Leitweg-ID for German public buyers, or the reference your customer gave you');
    need(doc.kind === 'invoice' && blank(doc.payment.iban), 'seller', 'iban', 'Your IBAN, so the customer knows where to pay');
    need(!endpointOf(b, format), 'buyer', 'email', 'The customer’s email address or Peppol ID (their electronic address)');
  }
  for (const [p, who] of [[s, 'seller'], [b, 'buyer']] as const) {
    const ep = endpointOf(p, format);
    const mine = who === 'seller' ? 'Your' : 'The customer’s';
    if (ep && ep.scheme === '0208' && !beEnterpriseOk(ep.id)) need(true, who, 'endpoint_id', `${mine} Peppol ID has a Belgian enterprise number that is not valid. Check the 10 digits`);
    if (ep && ep.scheme === 'EM' && !/^[^@\s]{2,}@[^@\s]+\.[^@\s]{2,}$/.test(ep.id)) need(true, who, 'email', `${mine} email address does not look right`);
  }
  if (format === 'peppol') {
    need(!endpointOf(s, format), 'seller', 'endpoint_id', 'Your Peppol ID, for example 0208:0123456789 (Belgian enterprise number) or 9930:DE123456789');
    need(!endpointOf(b, format), 'buyer', 'endpoint_id', 'The customer’s Peppol ID, for example 0208:0123456789');
    need(blank(doc.buyer_reference) && blank(doc.order_reference), 'buyer', 'buyer_reference', 'A buyer reference or the customer’s purchase order number');
  }
  if (format === 'xrechnung' && s.country && s.country !== 'DE') warnings.push('XRechnung is the German format. For other countries Peppol BIS is usually the better choice.');
  if (format === 'peppol' && b.country === 'DE' && !blank(doc.buyer_reference) && /^\d{2,12}-/.test(String(doc.buyer_reference))) {
    warnings.push('German public buyers usually need XRechnung. Peppol BIS is also accepted through Peppol.');
  }
  if ((cats.has('AE') || cats.has('K')) && b.country && s.country && b.country === s.country) warnings.push('Reverse charge and intra-EU supply are normally for customers in another country.');
  if (cats.has('K') && b.country && !EU.has(b.country)) warnings.push('Intra-EU supply is only for customers in another EU country. Use export for customers outside the EU.');
  const t = totals(doc);
  if (doc.stated_total != null && Math.abs(r2(doc.stated_total) - t.gross) >= 0.01) {
    warnings.push(`The e-invoice works out VAT per rate, so its total is ${t.gross.toFixed(2)} instead of ${Number(doc.stated_total).toFixed(2)} on the invoice.`);
  }
  // One message per field
  const seen = new Set<string>();
  const unique = missing.filter((m) => { const k = `${m.who}.${m.field}`; if (seen.has(k)) return false; seen.add(k); return true; });
  return { ok: unique.length === 0 && !(cats.has('O') && cats.size > 1), missing: unique, warnings };
}

// ---------- XML writing ----------

type Node = { n: string; a?: Record<string, string>; c: (Node | string)[] };
const esc = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
const escA = (s: string) => esc(s).replace(/"/g, '&quot;');
// Builds an element. Children that are null, undefined, false or empty text are dropped, and an element left with
// no children is dropped too, so optional data simply disappears.
function x(n: string, a: Record<string, string | null | undefined> | null, ...kids: (Node | string | number | null | undefined | false)[]): Node | null {
  const c: (Node | string)[] = [];
  for (const k of kids) {
    if (k === null || k === undefined || k === false) continue;
    if (typeof k === 'number') c.push(String(k));
    else if (typeof k === 'string') { if (k.trim() !== '') c.push(k.trim()); }
    else c.push(k);
  }
  if (c.length === 0) return null;
  const attrs: Record<string, string> = {};
  for (const [k, v] of Object.entries(a || {})) if (v !== null && v !== undefined && v !== '') attrs[k] = v;
  return { n, a: attrs, c };
}
function write(node: Node, depth = 0): string {
  const pad = '  '.repeat(depth);
  const attrs = Object.entries(node.a || {}).map(([k, v]) => ` ${k}="${escA(v)}"`).join('');
  if (node.c.length === 0) return `${pad}<${node.n}${attrs}/>`;
  if (node.c.length === 1 && typeof node.c[0] === 'string') return `${pad}<${node.n}${attrs}>${esc(node.c[0])}</${node.n}>`;
  const inner = node.c.map((k) => (typeof k === 'string' ? `${pad}  ${esc(k)}` : write(k, depth + 1))).join('\n');
  return `${pad}<${node.n}${attrs}>\n${inner}\n${pad}</${node.n}>`;
}
const doc = (root: Node | null) => `<?xml version="1.0" encoding="UTF-8"?>\n${write(root!)}\n`;
const clean = (v?: string | null) => (v == null ? '' : String(v).trim());
const vatClean = (v?: string | null) => clean(v).replace(/\s/g, '').toUpperCase();
const ibanClean = (v?: string | null) => clean(v).replace(/\s/g, '').toUpperCase();

function paymentTerms(d: EnDoc) {
  if (clean(d.payment.terms)) return clean(d.payment.terms);
  if (d.kind === 'credit_note') return d.preceding ? `Credit for invoice ${d.preceding.number}. It will be offset or refunded.` : 'This credit will be offset or refunded.';
  return d.due_date ? `Payment due by ${d.due_date}.` : '';
}
const meansCode = (d: EnDoc) => (clean(d.payment.iban) ? '58' : '1');

// ---------- UBL (XRechnung and Peppol) ----------

const UBL_NS = {
  invoice: 'urn:oasis:names:specification:ubl:schema:xsd:Invoice-2',
  credit_note: 'urn:oasis:names:specification:ubl:schema:xsd:CreditNote-2',
  cac: 'urn:oasis:names:specification:ubl:schema:xsd:CommonAggregateComponents-2',
  cbc: 'urn:oasis:names:specification:ubl:schema:xsd:CommonBasicComponents-2'
};

function ublParty(p: EnParty, format: EnFormat, onlyO: boolean, seller: boolean) {
  const ep = endpointOf(p, format);
  const vat = vatClean(p.vat_id);
  return x('cac:Party', null,
    ep && x('cbc:EndpointID', { schemeID: ep.scheme }, ep.id),
    x('cac:PartyName', null, x('cbc:Name', null, clean(p.trading_name) || clean(p.name))),
    x('cac:PostalAddress', null,
      x('cbc:StreetName', null, clean(p.street)),
      x('cbc:CityName', null, clean(p.city)),
      x('cbc:PostalZone', null, clean(p.postal_code)),
      x('cac:Country', null, x('cbc:IdentificationCode', null, clean(p.country).toUpperCase()))),
    !onlyO && vat && x('cac:PartyTaxScheme', null, x('cbc:CompanyID', null, vat), x('cac:TaxScheme', null, x('cbc:ID', null, 'VAT'))),
    seller && !onlyO && clean(p.tax_number) && x('cac:PartyTaxScheme', null, x('cbc:CompanyID', null, clean(p.tax_number)), x('cac:TaxScheme', null, x('cbc:ID', null, 'FC'))),
    x('cac:PartyLegalEntity', null, x('cbc:RegistrationName', null, clean(p.name)), x('cbc:CompanyID', null, clean(p.legal_id))),
    x('cac:Contact', null, x('cbc:Name', null, clean(p.contact_name)), x('cbc:Telephone', null, clean(p.phone)), x('cbc:ElectronicMail', null, clean(p.email))));
}

export function buildUbl(d: EnDoc, format: 'xrechnung' | 'peppol'): string {
  const credit = d.kind === 'credit_note';
  const t = totals(d);
  const cur = { currencyID: d.currency };
  const onlyO = t.groups.length > 0 && t.groups.every((g) => g.category === 'O');
  const hasK = t.groups.some((g) => g.category === 'K');
  const lines = d.lines.map(normLine);
  const root = x(credit ? 'CreditNote' : 'Invoice', { xmlns: credit ? UBL_NS.credit_note : UBL_NS.invoice, 'xmlns:cac': UBL_NS.cac, 'xmlns:cbc': UBL_NS.cbc },
    x('cbc:CustomizationID', null, format === 'xrechnung' ? XRECHNUNG_ID : PEPPOL_ID),
    x('cbc:ProfileID', null, PEPPOL_PROFILE),
    x('cbc:ID', null, d.number),
    x('cbc:IssueDate', null, d.issue_date),
    !credit && x('cbc:DueDate', null, clean(d.due_date)),
    x(credit ? 'cbc:CreditNoteTypeCode' : 'cbc:InvoiceTypeCode', null, credit ? '381' : '380'),
    x('cbc:Note', null, clean(d.note)),
    x('cbc:DocumentCurrencyCode', null, d.currency),
    x('cbc:BuyerReference', null, clean(d.buyer_reference)),
    x('cac:OrderReference', null, x('cbc:ID', null, clean(d.order_reference))),
    d.preceding && x('cac:BillingReference', null, x('cac:InvoiceDocumentReference', null, x('cbc:ID', null, d.preceding.number), x('cbc:IssueDate', null, d.preceding.date))),
    x('cac:AccountingSupplierParty', null, ublParty(d.seller, format, onlyO, true)),
    x('cac:AccountingCustomerParty', null, ublParty(d.buyer, format, onlyO, false)),
    x('cac:Delivery', null,
      x('cbc:ActualDeliveryDate', null, clean(d.delivery_date)),
      hasK && x('cac:DeliveryLocation', null, x('cac:Address', null,
        x('cbc:StreetName', null, clean(d.buyer.street)),
        x('cbc:CityName', null, clean(d.buyer.city)),
        x('cbc:PostalZone', null, clean(d.buyer.postal_code)),
        x('cac:Country', null, x('cbc:IdentificationCode', null, clean(d.buyer.country).toUpperCase()))))),
    x('cac:PaymentMeans', null,
      x('cbc:PaymentMeansCode', null, meansCode(d)),
      x('cbc:PaymentID', null, d.number),
      clean(d.payment.iban) && x('cac:PayeeFinancialAccount', null,
        x('cbc:ID', null, ibanClean(d.payment.iban)),
        x('cbc:Name', null, clean(d.payment.account_name)),
        x('cac:FinancialInstitutionBranch', null, x('cbc:ID', null, clean(d.payment.bic).toUpperCase())))),
    x('cac:PaymentTerms', null, x('cbc:Note', null, paymentTerms(d))),
    x('cac:TaxTotal', null,
      x('cbc:TaxAmount', cur, amt(t.tax)),
      ...t.groups.map((g) => x('cac:TaxSubtotal', null,
        x('cbc:TaxableAmount', cur, amt(g.base)),
        x('cbc:TaxAmount', cur, amt(g.tax)),
        x('cac:TaxCategory', null,
          x('cbc:ID', null, g.category),
          g.category !== 'O' && x('cbc:Percent', null, num(g.rate, 2)),
          ['E', 'AE', 'K', 'G', 'O'].includes(g.category) && x('cbc:TaxExemptionReasonCode', null, clean(g.code)),
          ['E', 'AE', 'K', 'G', 'O'].includes(g.category) && x('cbc:TaxExemptionReason', null, clean(g.reason)),
          x('cac:TaxScheme', null, x('cbc:ID', null, 'VAT')))))),
    x('cac:LegalMonetaryTotal', null,
      x('cbc:LineExtensionAmount', cur, amt(t.lines)),
      x('cbc:TaxExclusiveAmount', cur, amt(t.lines)),
      x('cbc:TaxInclusiveAmount', cur, amt(t.gross)),
      x('cbc:PayableAmount', cur, amt(t.payable))),
    ...lines.map((l, i) => x(credit ? 'cac:CreditNoteLine' : 'cac:InvoiceLine', null,
      x('cbc:ID', null, String(i + 1)),
      x(credit ? 'cbc:CreditedQuantity' : 'cbc:InvoicedQuantity', { unitCode: 'C62' }, num(l.quantity)),
      x('cbc:LineExtensionAmount', cur, amt(lineNet(l))),
      x('cac:Item', null,
        x('cbc:Name', null, itemName(l.description)),
        x('cac:ClassifiedTaxCategory', null,
          x('cbc:ID', null, l.category),
          l.category !== 'O' && x('cbc:Percent', null, num(l.category === 'S' ? l.rate : 0, 2)),
          x('cac:TaxScheme', null, x('cbc:ID', null, 'VAT')))),
      x('cac:Price', null, x('cbc:PriceAmount', cur, num(l.unit_price))))));
  return doc(root);
}

const itemName = (s: string) => (clean(s) || 'Item').replace(/\s+/g, ' ').slice(0, 200);

// ---------- CII (ZUGFeRD / Factur-X, EN 16931 profile) ----------

const CII_NS = {
  rsm: 'urn:un:unece:uncefact:data:standard:CrossIndustryInvoice:100',
  ram: 'urn:un:unece:uncefact:data:standard:ReusableAggregateBusinessInformationEntity:100',
  qdt: 'urn:un:unece:uncefact:data:standard:QualifiedDataType:100',
  udt: 'urn:un:unece:uncefact:data:standard:UnqualifiedDataType:100'
};
const d102 = (iso: string) => iso.replace(/-/g, '').slice(0, 8);

function ciiParty(name: string, p: EnParty, onlyO: boolean, seller: boolean) {
  const ep = endpointOf(p, 'zugferd');
  const vat = vatClean(p.vat_id);
  return x(name, null,
    x('ram:Name', null, clean(p.name)),
    x('ram:SpecifiedLegalOrganization', null, x('ram:ID', null, clean(p.legal_id)), x('ram:TradingBusinessName', null, clean(p.trading_name))),
    seller && x('ram:DefinedTradeContact', null,
      x('ram:PersonName', null, clean(p.contact_name)),
      x('ram:TelephoneUniversalCommunication', null, x('ram:CompleteNumber', null, clean(p.phone))),
      x('ram:EmailURIUniversalCommunication', null, x('ram:URIID', null, clean(p.email)))),
    x('ram:PostalTradeAddress', null,
      x('ram:PostcodeCode', null, clean(p.postal_code)),
      x('ram:LineOne', null, clean(p.street)),
      x('ram:CityName', null, clean(p.city)),
      x('ram:CountryID', null, clean(p.country).toUpperCase())),
    ep && x('ram:URIUniversalCommunication', null, x('ram:URIID', { schemeID: ep.scheme }, ep.id)),
    !onlyO && vat && x('ram:SpecifiedTaxRegistration', null, x('ram:ID', { schemeID: 'VA' }, vat)),
    seller && !onlyO && clean(p.tax_number) && x('ram:SpecifiedTaxRegistration', null, x('ram:ID', { schemeID: 'FC' }, clean(p.tax_number))));
}

export function buildCii(d: EnDoc): string {
  const t = totals(d);
  const cur = { currencyID: d.currency };
  const onlyO = t.groups.length > 0 && t.groups.every((g) => g.category === 'O');
  const hasK = t.groups.some((g) => g.category === 'K');
  const lines = d.lines.map(normLine);
  const exempt = (c: EnCategory) => ['E', 'AE', 'K', 'G', 'O'].includes(c);
  const root = x('rsm:CrossIndustryInvoice', { 'xmlns:rsm': CII_NS.rsm, 'xmlns:ram': CII_NS.ram, 'xmlns:qdt': CII_NS.qdt, 'xmlns:udt': CII_NS.udt },
    x('rsm:ExchangedDocumentContext', null, x('ram:GuidelineSpecifiedDocumentContextParameter', null, x('ram:ID', null, EN_ID))),
    x('rsm:ExchangedDocument', null,
      x('ram:ID', null, d.number),
      x('ram:TypeCode', null, d.kind === 'credit_note' ? '381' : '380'),
      x('ram:IssueDateTime', null, x('udt:DateTimeString', { format: '102' }, d102(d.issue_date))),
      x('ram:IncludedNote', null, x('ram:Content', null, clean(d.note)))),
    x('rsm:SupplyChainTradeTransaction', null,
      ...lines.map((l, i) => x('ram:IncludedSupplyChainTradeLineItem', null,
        x('ram:AssociatedDocumentLineDocument', null, x('ram:LineID', null, String(i + 1))),
        x('ram:SpecifiedTradeProduct', null, x('ram:Name', null, itemName(l.description))),
        x('ram:SpecifiedLineTradeAgreement', null, x('ram:NetPriceProductTradePrice', null, x('ram:ChargeAmount', null, num(l.unit_price)))),
        x('ram:SpecifiedLineTradeDelivery', null, x('ram:BilledQuantity', { unitCode: 'C62' }, num(l.quantity))),
        x('ram:SpecifiedLineTradeSettlement', null,
          x('ram:ApplicableTradeTax', null,
            x('ram:TypeCode', null, 'VAT'),
            x('ram:CategoryCode', null, l.category),
            l.category !== 'O' && x('ram:RateApplicablePercent', null, num(l.category === 'S' ? l.rate : 0, 2))),
          x('ram:SpecifiedTradeSettlementLineMonetarySummation', null, x('ram:LineTotalAmount', null, amt(lineNet(l))))))),
      x('ram:ApplicableHeaderTradeAgreement', null,
        x('ram:BuyerReference', null, clean(d.buyer_reference)),
        ciiParty('ram:SellerTradeParty', d.seller, onlyO, true),
        ciiParty('ram:BuyerTradeParty', d.buyer, onlyO, false),
        x('ram:BuyerOrderReferencedDocument', null, x('ram:IssuerAssignedID', null, clean(d.order_reference)))),
      // Delivery must be present even when empty
      x('ram:ApplicableHeaderTradeDelivery', null,
        hasK && x('ram:ShipToTradeParty', null, x('ram:PostalTradeAddress', null,
          x('ram:PostcodeCode', null, clean(d.buyer.postal_code)),
          x('ram:LineOne', null, clean(d.buyer.street)),
          x('ram:CityName', null, clean(d.buyer.city)),
          x('ram:CountryID', null, clean(d.buyer.country).toUpperCase()))),
        clean(d.delivery_date) && x('ram:ActualDeliverySupplyChainEvent', null, x('ram:OccurrenceDateTime', null, x('udt:DateTimeString', { format: '102' }, d102(clean(d.delivery_date))))))
        || { n: 'ram:ApplicableHeaderTradeDelivery', c: [] },
      x('ram:ApplicableHeaderTradeSettlement', null,
        x('ram:PaymentReference', null, d.number),
        x('ram:InvoiceCurrencyCode', null, d.currency),
        x('ram:SpecifiedTradeSettlementPaymentMeans', null,
          x('ram:TypeCode', null, meansCode(d)),
          clean(d.payment.iban) && x('ram:PayeePartyCreditorFinancialAccount', null,
            x('ram:IBANID', null, ibanClean(d.payment.iban)),
            x('ram:AccountName', null, clean(d.payment.account_name))),
          clean(d.payment.iban) && clean(d.payment.bic) && x('ram:PayeeSpecifiedCreditorFinancialInstitution', null, x('ram:BICID', null, clean(d.payment.bic).toUpperCase()))),
        ...t.groups.map((g) => x('ram:ApplicableTradeTax', null,
          x('ram:CalculatedAmount', null, amt(g.tax)),
          x('ram:TypeCode', null, 'VAT'),
          exempt(g.category) && x('ram:ExemptionReason', null, clean(g.reason)),
          x('ram:BasisAmount', null, amt(g.base)),
          x('ram:CategoryCode', null, g.category),
          exempt(g.category) && x('ram:ExemptionReasonCode', null, clean(g.code)),
          g.category !== 'O' && x('ram:RateApplicablePercent', null, num(g.rate, 2)))),
        x('ram:SpecifiedTradePaymentTerms', null,
          x('ram:Description', null, paymentTerms(d)),
          d.kind === 'invoice' && clean(d.due_date) && x('ram:DueDateDateTime', null, x('udt:DateTimeString', { format: '102' }, d102(clean(d.due_date))))),
        x('ram:SpecifiedTradeSettlementHeaderMonetarySummation', null,
          x('ram:LineTotalAmount', null, amt(t.lines)),
          x('ram:TaxBasisTotalAmount', null, amt(t.lines)),
          x('ram:TaxTotalAmount', cur, amt(t.tax)),
          x('ram:GrandTotalAmount', null, amt(t.gross)),
          x('ram:DuePayableAmount', null, amt(t.payable))),
        d.preceding && x('ram:InvoiceReferencedDocument', null,
          x('ram:IssuerAssignedID', null, d.preceding.number),
          x('ram:FormattedIssueDateTime', null, x('qdt:DateTimeString', { format: '102' }, d102(d.preceding.date)))))));
  return doc(root);
}

export function build(d: EnDoc, format: EnFormat): { xml: string; filename: string } {
  const xml = format === 'zugferd' ? buildCii(d) : buildUbl(d, format);
  const safe = d.number.replace(/[^A-Za-z0-9._-]+/g, '-');
  return { xml, filename: `${safe}-${FORMATS.find((f) => f.id === format)!.file}.xml` };
}

// ---------- From the database ----------
// accounting.en16931_data (migration 990) returns the document, the seller settings, the buyer and the lines with
// their tax category. This turns it into an EnDoc.

export type EnData = {
  kind: 'invoice' | 'credit_note';
  number: string; issue_date: string; due_date: string | null; currency: string; description: string | null;
  amount: number; tax_amount: number;
  preceding: { number: string; date: string } | null;
  credit: { amount: number; tax_amount: number; reason: string | null } | null;
  customer_id?: string | null; seller_saved?: boolean;
  seller: EnParty & { iban?: string | null; bic?: string | null; account_name?: string | null; payment_terms?: string | null };
  buyer: EnParty & { buyer_reference?: string | null; vat_treatment?: string | null; saved?: boolean };
  lines: { description: string; quantity: number; unit_price: number; rate: number | null; category: string | null; exemption_code: string | null; exemption_reason: string | null }[];
};

// The ERP's own categories (einvoice.tax_categories, ZATCA based) mapped to EN 16931 VAT category codes
const fromErp = (category: string | null, rate: number): EnCategory => {
  switch ((category || '').toUpperCase()) {
    case 'S': return rate > 0 ? 'S' : 'Z';
    case 'Z': case 'ZC': return 'Z';
    case 'ZX': return 'G';
    case 'E': return 'E';
    case 'O': return 'O';
    case 'AE': case 'RCM': return 'AE';
    case 'K': return 'K';
    case 'G': return 'G';
    default: return rate > 0 ? 'S' : 'Z';
  }
};
const TREATMENT: Record<string, EnCategory> = { reverse_charge: 'AE', intra_eu: 'K', export: 'G' };

export function fromData(data: EnData, extra?: { buyer_reference?: string; order_reference?: string }): EnDoc {
  const treat = TREATMENT[data.buyer.vat_treatment || ''];
  const toLine = (l: EnData['lines'][number]): EnLine => {
    const rate = Number(l.rate || 0);
    let category = fromErp(l.category, rate);
    // A customer marked reverse charge, intra-EU or export moves untaxed lines to that category
    if (treat && rate === 0 && category !== 'E' && category !== 'O') category = treat;
    return { description: l.description, quantity: Number(l.quantity), unit_price: Number(l.unit_price), category, rate: category === 'S' ? rate : 0,
      exemption_code: l.exemption_code, exemption_reason: l.exemption_reason };
  };
  // A line whose tax rate was deleted later comes with rate null: work it out from the tax the invoice stored
  const known = data.lines.filter((l) => l.rate != null);
  const unknown = data.lines.filter((l) => l.rate == null);
  let inferred = 0;
  if (unknown.length) {
    const knownTax = known.reduce((s, l) => s + Number(l.quantity) * Number(l.unit_price) * Number(l.rate) / 100, 0);
    const unknownNet = unknown.reduce((s, l) => s + Number(l.quantity) * Number(l.unit_price), 0);
    inferred = unknownNet > 0 ? Math.max(0, Math.round((Number(data.tax_amount) - knownTax) / unknownNet * 10000) / 100) : 0;
  }
  let lines = data.lines.map((l) => toLine(l.rate == null ? { ...l, rate: inferred } : l));
  if (data.kind === 'credit_note' && data.credit) {
    // A credit note has no lines of its own: credit the invoice's VAT groups in proportion
    const net = r2(Number(data.credit.amount) - Number(data.credit.tax_amount));
    const groups = new Map<string, { l: EnLine; base: number }>();
    for (const l of lines) {
      const k = `${l.category}|${l.rate}`;
      const g = groups.get(k) || { l, base: 0 };
      g.base += lineNet(normLine(l));
      groups.set(k, g);
    }
    const all = Array.from(groups.values());
    const whole = all.reduce((s, g) => s + g.base, 0);
    let left = net;
    const label = `Credit for invoice ${data.preceding?.number || ''}${data.credit.reason ? `: ${data.credit.reason}` : ''}`.trim();
    lines = all.length === 0 ? [{ description: label, quantity: 1, unit_price: net, category: 'Z', rate: 0 }]
      : all.map((g, i) => {
        const part = i === all.length - 1 ? r2(left) : r2(whole ? net * g.base / whole : net / all.length);
        left = r2(left - part);
        return { ...g.l, description: label, quantity: 1, unit_price: part };
      });
  }
  const s = data.seller;
  return {
    kind: data.kind,
    number: data.number,
    issue_date: data.issue_date,
    due_date: data.due_date,
    // The supply date (German law asks for it): the invoice date, or for a credit note the credited invoice's date
    delivery_date: data.kind === 'invoice' ? data.issue_date : data.preceding?.date || data.issue_date,
    currency: (data.currency || 'EUR').toUpperCase(),
    buyer_reference: extra?.buyer_reference ?? data.buyer.buyer_reference ?? null,
    order_reference: extra?.order_reference || null,
    note: data.kind === 'credit_note' ? data.credit?.reason || null : data.description,
    preceding: data.preceding,
    seller: s,
    buyer: data.buyer,
    lines,
    payment: { iban: s.iban, bic: s.bic, account_name: s.account_name, terms: s.payment_terms },
    stated_total: data.kind === 'credit_note' ? Number(data.credit?.amount ?? 0) : Number(data.amount)
  };
}
