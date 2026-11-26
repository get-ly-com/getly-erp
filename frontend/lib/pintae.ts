// UAE e-invoices in PINT AE (Peppol International, UAE specialisation) for the UAE e-invoicing mandate (migration 1031).
// Tax invoices (380), commercial invoices (480, outside VAT), credit notes (381) and self-billing (389 / 261).
// Browser safe and self-contained (no imports), so scripts/pintae can run it in Node.
//
// Follows PINT AE 1.0.4 (final, 2 June 2026, docs.peppol.eu/poac/ae/pint-ae) and the MoF "Mandatory fields" v1.1
// (28 Oct 2026). The XML is checked against the official schematron in resources.zip by scripts/pintae/validate.py.
// The UBL builder for Europe (lib/en16931.ts) is EN 16931 only; PINT AE needs a different element set, so it lives here.

export type AeEmirate = 'AUH' | 'DXB' | 'SHJ' | 'UAQ' | 'FUJ' | 'AJM' | 'RAK';
export type AeCategory = 'S' | 'Z' | 'E' | 'O' | 'AE';
export type AeRegType = 'TL' | 'EID' | 'PAS' | 'CD';
export type AeItemType = 'G' | 'S' | 'B';

export const EMIRATES: { id: AeEmirate; label: string }[] = [
  { id: 'AUH', label: 'Abu Dhabi' }, { id: 'DXB', label: 'Dubai' }, { id: 'SHJ', label: 'Sharjah' }, { id: 'AJM', label: 'Ajman' },
  { id: 'UAQ', label: 'Umm Al Quwain' }, { id: 'RAK', label: 'Ras Al Khaimah' }, { id: 'FUJ', label: 'Fujairah' }
];
export const REG_TYPES: { id: AeRegType; label: string }[] = [
  { id: 'TL', label: 'Trade licence' }, { id: 'EID', label: 'Emirates ID' }, { id: 'PAS', label: 'Passport' }, { id: 'CD', label: 'Cabinet decision' }
];
export const CATEGORY_LABEL: Record<AeCategory, string> = {
  S: 'Standard rate (5%)', Z: 'Zero rate', E: 'Exempt', O: 'Outside the scope of VAT', AE: 'Reverse charge'
};
// Exempt supplies (VAT Decree-Law Art. 46) and reverse-charge goods (Art. 48), from the PINT AE code lists
export const EXEMPTIONS = [
  { code: 'DL8.46.1', text: 'Certain financial services' }, { code: 'DL8.46.2', text: 'Residential units (lease or sale)' },
  { code: 'DL8.46.3', text: 'Bare land' }, { code: 'DL8.46.4', text: 'Local passenger transport' }
];
export const RC_GOODS = [
  { code: 'DL8.48.8.2', text: 'Electronic devices' }, { code: 'DL8.48.8.1', text: 'Gold and diamonds' },
  { code: 'DL8.48.3.1', text: 'Crude or refined oil' }, { code: 'DL8.48.3.2', text: 'Natural gas' }, { code: 'DL8.48.3.3', text: 'Pure hydrocarbons' }
];
export const CREDIT_REASONS = [
  { code: 'DL8.61.1.A', text: 'The supply was cancelled' },
  { code: 'DL8.61.1.B', text: 'The tax treatment changed because the nature of the supply changed' },
  { code: 'DL8.61.1.C', text: 'The agreed price was changed' },
  { code: 'DL8.61.1.D', text: 'The goods or services were returned' },
  { code: 'DL8.61.1.E', text: 'Tax was charged or applied in error' },
  { code: 'VD', text: 'Volume discount' }
];
// Fixed participant ids from the MoF guidelines (s.10.2, 10.4)
export const PREDEFINED = { deemed: '9900000097', not_on_einvoicing: '9900000098', export_no_peppol: '9900000099' };

export const IDS = {
  billing: { customization: 'urn:peppol:pint:billing-1@ae-1', profile: 'urn:peppol:bis:billing' },
  selfbilling: { customization: 'urn:peppol:pint:selfbilling-1@ae-1', profile: 'urn:peppol:bis:selfbilling' }
};

export type AeParty = {
  name: string; trading_name?: string | null;
  street?: string | null; city?: string | null; emirate?: string | null; region?: string | null; postal_code?: string | null; country?: string | null;
  trn?: string | null;                       // 15-digit VAT registration number
  tin?: string | null;                       // 10-digit tax id (first 10 digits of the TRN); used as the Peppol id
  endpoint?: string | null;                  // Peppol participant id, "0235:1234567890" or other scheme for foreign buyers
  legal_id?: string | null; legal_type?: AeRegType | null; legal_authority?: string | null; passport_country?: string | null;
  contact_name?: string | null; phone?: string | null; email?: string | null;
};

export type AeLine = {
  description: string; name?: string | null; quantity: number; unit_price: number; unit?: string | null;
  category: AeCategory; rate: number;
  item_type?: AeItemType | null; hs_code?: string | null; sac_code?: string | null;
  exemption_code?: string | null; goods_type?: string | null;
  gtin?: string | null;                      // item standard id (GTIN, scheme 0160); needed for reverse-charge goods
};

export type AeFlags = {
  free_zone?: boolean; deemed_supply?: boolean; margin?: boolean; summary?: boolean;
  continuous?: boolean; agent?: boolean; ecommerce?: boolean; exports?: boolean;
};

export type AeDoc = {
  kind: 'invoice' | 'credit_note';
  commercial?: boolean;                      // 480: no VAT on the document (seller not VAT registered or all outside scope)
  self_billing?: boolean;                    // buyer issues on the seller's behalf (both VAT registered)
  number: string; uuid: string; issue_date: string; due_date?: string | null;
  currency: string; fx_rate?: number | null; // AED per one unit of currency, needed when currency is not AED
  flags?: AeFlags;
  buyer_reference?: string | null; order_reference?: string | null; note?: string | null;
  period?: { start: string; end: string } | null;
  preceding?: { number: string; date: string } | null;
  credit_reason?: string | null;
  seller: AeParty; buyer: AeParty; lines: AeLine[];
  principal_trn?: string | null;             // disclosed agent billing
  beneficiary_id?: string | null;            // free zone supplies
  delivery?: { street?: string | null; city?: string | null; region?: string | null; country?: string | null } | null;
  incoterms?: string | null;
  payment: { means?: string | null; iban?: string | null; account_name?: string | null; terms?: string | null };
  stated_total?: number | null;
};

// ---------- Numbers ----------

const r2 = (n: number) => (Math.sign(n) * Math.round(Math.abs(n) * 100 + 1e-9)) / 100;
const amt = (n: number) => r2(n).toFixed(2);
const num = (n: number, max = 4) => {
  const s = (Math.round(n * 10 ** max) / 10 ** max).toFixed(max).replace(/\.?0+$/, '');
  return s === '-0' ? '0' : s;
};
export const lineNet = (l: AeLine) => r2(l.quantity * l.unit_price);
export const lineTax = (l: AeLine) => (l.category === 'S' ? r2(lineNet(l) * l.rate / 100) : 0);
const normLine = (l: AeLine) => (l.unit_price < 0 ? { ...l, quantity: -l.quantity, unit_price: -l.unit_price } : l);

export type AeTotals = { groups: { category: AeCategory; rate: number; base: number; tax: number; code?: string | null }[]; lines: number; tax: number; gross: number };

export function totals(d: AeDoc): AeTotals {
  const map = new Map<string, AeTotals['groups'][number]>();
  for (const raw of d.lines) {
    const l = normLine(raw);
    const rate = l.category === 'S' ? l.rate : 0;
    const code = l.category === 'E' ? l.exemption_code || null : null;
    const k = `${l.category}|${rate}|${code || ''}`;
    const g = map.get(k) || { category: l.category, rate, base: 0, tax: 0, code };
    g.base = r2(g.base + lineNet(l));
    map.set(k, g);
  }
  const groups = Array.from(map.values()).map((g) => ({ ...g, tax: g.category === 'S' ? r2(g.base * g.rate / 100) : 0 }));
  const lines = r2(groups.reduce((s, g) => s + g.base, 0));
  const tax = r2(groups.reduce((s, g) => s + g.tax, 0));
  return { groups, lines, tax, gross: r2(lines + tax) };
}

export const flagString = (f: AeFlags = {}) =>
  [f.free_zone, f.deemed_supply, f.margin, f.summary, f.continuous, f.agent, f.ecommerce, f.exports].map((b) => (b ? '1' : '0')).join('');

// ---------- Checks ----------

export type AeGap = { field: string; who: 'seller' | 'buyer' | 'document' | 'line'; label: string };
export type AeCheck = { ok: boolean; missing: AeGap[]; warnings: string[] };

const blank = (v?: string | null) => !v || !String(v).trim();
const digits = (v?: string | null) => String(v || '').replace(/[\s-]/g, '');
export const trnOk = (v?: string | null) => /^1\d{12}03$/.test(digits(v));
export const tinOk = (v?: string | null) => /^1\d{9}$/.test(digits(v));
export const tinOf = (p: AeParty) => (tinOk(p.tin) ? digits(p.tin) : trnOk(p.trn) ? digits(p.trn).slice(0, 10) : null);
export const emirateOk = (v?: string | null) => EMIRATES.some((e) => e.id === String(v || '').toUpperCase());

export function endpointOf(p: AeParty): { scheme: string; id: string } | null {
  const m = /^\s*(\d{4})\s*:\s*(.+?)\s*$/.exec(p.endpoint || '');
  if (m) return { scheme: m[1], id: m[2] };
  const country = String(p.country || '').toUpperCase();
  if (country === 'AE' || !country) { const tin = tinOf(p); if (tin) return { scheme: '0235', id: tin }; }
  return null;
}

export function check(d: AeDoc): AeCheck {
  const missing: AeGap[] = [];
  const warnings: string[] = [];
  const need = (cond: boolean, who: AeGap['who'], field: string, label: string) => { if (cond) missing.push({ who, field, label }); };
  const s = d.seller, b = d.buyer, f = d.flags || {};
  const buyerAe = String(b.country || 'AE').toUpperCase() === 'AE';
  const cats = new Set(d.lines.map((l) => l.category));
  const credit = d.kind === 'credit_note';

  need(blank(s.name), 'seller', 'name', 'Your legal company name');
  need(blank(s.street), 'seller', 'street', 'Your street address');
  need(blank(s.city), 'seller', 'city', 'Your city');
  need(!emirateOk(s.emirate), 'seller', 'emirate', 'Your emirate');
  need(!d.commercial && !trnOk(s.trn), 'seller', 'trn', 'Your TRN: 15 digits, starting with 1 and ending in 03');
  need(!!d.commercial && !trnOk(s.trn) && !tinOk(s.tin), 'seller', 'tin', 'Your TRN or your 10-digit tax number (TIN)');
  need(!endpointOf(s), 'seller', 'endpoint', 'Your Peppol ID (0235 followed by the first 10 digits of your TRN)');
  need(blank(s.legal_id), 'seller', 'legal_id', 'Your trade licence (or other legal registration) number');
  need(!s.legal_type, 'seller', 'legal_type', 'What kind of legal registration that is (trade licence, Emirates ID, passport or cabinet decision)');
  need(s.legal_type === 'TL' && blank(s.legal_authority), 'seller', 'legal_authority', 'The authority that issued your trade licence');
  need(s.legal_type === 'PAS' && blank(s.passport_country), 'seller', 'passport_country', 'The country that issued the passport');

  need(blank(b.name), 'buyer', 'name', 'The customer’s legal name');
  need(blank(b.street), 'buyer', 'street', 'The customer’s street address');
  need(blank(b.city), 'buyer', 'city', 'The customer’s city');
  need(buyerAe && !emirateOk(b.emirate), 'buyer', 'emirate', 'The customer’s emirate');
  need(!buyerAe && blank(b.region), 'buyer', 'region', 'The customer’s state or region');
  need(!endpointOf(b), 'buyer', 'endpoint', 'The customer’s Peppol ID (for UAE customers, 0235 and the first 10 digits of their TRN)');
  if (buyerAe && endpointOf(b)?.scheme === '0235') {
    need(blank(b.legal_id) && !(cats.has('AE') || trnOk(b.trn)) , 'buyer', 'legal_id', 'The customer’s trade licence number or TRN');
  }
  if (endpointOf(b)?.scheme === '0235' && !blank(b.legal_id)) need(!b.legal_type, 'buyer', 'legal_type', 'What kind of legal registration the customer’s number is');
  need(b.legal_type === 'TL' && !blank(b.legal_id) && blank(b.legal_authority), 'buyer', 'legal_authority', 'The authority that issued the customer’s trade licence');
  need(b.legal_type === 'PAS' && !blank(b.legal_id) && blank(b.passport_country), 'buyer', 'passport_country', 'The country that issued the customer’s passport');
  need(!blank(b.trn) && !trnOk(b.trn), 'buyer', 'trn', 'The customer’s TRN must be 15 digits, starting with 1 and ending in 03');
  need(cats.has('AE') && !trnOk(b.trn), 'buyer', 'trn', 'The customer’s TRN (needed for reverse charge)');
  need((credit || d.commercial) && blank(b.legal_id), 'buyer', 'legal_id', 'The customer’s trade licence or other legal registration number');

  need(d.lines.length === 0, 'document', 'lines', 'At least one line');
  need(blank(d.uuid), 'document', 'uuid', 'A unique id for the document');
  need(d.currency !== 'AED' && !(Number(d.fx_rate) > 0), 'document', 'fx_rate', 'The exchange rate to dirhams (AED)');
  need(credit && !d.credit_reason, 'document', 'credit_reason', 'Why the credit note is issued');
  need(credit && d.credit_reason !== 'VD' && !d.preceding, 'document', 'preceding', 'The invoice this credit note corrects');
  need(!credit && !d.commercial && t(d).gross > 0 && blank(d.due_date), 'document', 'due_date', 'The payment due date');
  need(!!f.agent && !trnOk(d.principal_trn), 'document', 'principal_trn', 'The principal’s TRN (for agent billing)');
  need(!!f.free_zone && blank(d.beneficiary_id), 'document', 'beneficiary_id', 'The beneficiary id (for free zone supplies)');
  need(!!f.summary && !d.period, 'document', 'period', 'The period a summary invoice covers');
  need(!!(f.exports || f.ecommerce) && (!d.delivery || blank(d.delivery.street) || blank(d.delivery.city) || blank(d.delivery.country)), 'document', 'delivery', 'The delivery address');
  need(!!f.exports && blank(d.incoterms), 'document', 'incoterms', 'The Incoterms (for example CIF or FOB)');
  need(!!f.margin, 'document', 'margin', 'Margin scheme invoices are not supported yet');
  need(String(d.payment.means || '') === '30' && blank(d.payment.iban), 'seller', 'iban', 'Your IBAN, for payment by bank transfer');

  d.lines.forEach((l, i) => {
    const n = `Line ${i + 1}`;
    need(blank(l.description), 'line', `description.${i}`, `${n}: a description`);
    const type = l.item_type || 'S';
    need((type === 'G' || type === 'B') && blank(l.hs_code), 'line', `hs_code.${i}`, `${n}: the HS code (goods)`);
    need(l.category === 'E' && !EXEMPTIONS.some((e) => e.code === l.exemption_code), 'line', `exemption_code.${i}`, `${n}: why it is exempt`);
    need(l.category === 'AE' && !RC_GOODS.some((e) => e.code === l.goods_type), 'line', `goods_type.${i}`, `${n}: the reverse-charge goods type`);
    need(l.category === 'AE' && !/^\d{8,14}$/.test(clean(l.gtin)), 'line', `gtin.${i}`, `${n}: the product barcode (GTIN), needed for reverse-charge goods`);
    need(l.category === 'S' && l.rate !== 5, 'line', `rate.${i}`, `${n}: the UAE standard rate is 5%`);
    need(!!d.commercial && l.category !== 'O', 'line', `category.${i}`, `${n}: a commercial invoice can only have lines outside the scope of VAT`);
  });
  if (!d.commercial && cats.has('O') && cats.size > 1) warnings.push('Lines outside the scope of VAT are usually invoiced separately.');
  if (d.stated_total != null && Math.abs(r2(d.stated_total) - t(d).gross) >= 0.01) {
    warnings.push(`The e-invoice works out VAT per rate, so its total is ${t(d).gross.toFixed(2)} instead of ${Number(d.stated_total).toFixed(2)}.`);
  }
  const seen = new Set<string>();
  const unique = missing.filter((m) => { const k = `${m.who}.${m.field}`; if (seen.has(k)) return false; seen.add(k); return true; });
  return { ok: unique.length === 0, missing: unique, warnings };
}
const t = totals;

// ---------- XML ----------

type Node = { n: string; a?: Record<string, string>; c: (Node | string)[] };
const esc = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
const escA = (s: string) => esc(s).replace(/"/g, '&quot;');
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
  if (node.c.length === 1 && typeof node.c[0] === 'string') return `${pad}<${node.n}${attrs}>${esc(node.c[0])}</${node.n}>`;
  const inner = node.c.map((k) => (typeof k === 'string' ? `${pad}  ${esc(k)}` : write(k, depth + 1))).join('\n');
  return `${pad}<${node.n}${attrs}>\n${inner}\n${pad}</${node.n}>`;
}
const clean = (v?: string | null) => (v == null ? '' : String(v).trim());
const NS = {
  invoice: 'urn:oasis:names:specification:ubl:schema:xsd:Invoice-2',
  credit_note: 'urn:oasis:names:specification:ubl:schema:xsd:CreditNote-2',
  cac: 'urn:oasis:names:specification:ubl:schema:xsd:CommonAggregateComponents-2',
  cbc: 'urn:oasis:names:specification:ubl:schema:xsd:CommonBasicComponents-2'
};

function address(p: { street?: string | null; city?: string | null; postal_code?: string | null; emirate?: string | null; region?: string | null; country?: string | null }, tag = 'cac:PostalAddress') {
  const country = (clean(p.country) || 'AE').toUpperCase();
  return x(tag, null,
    x('cbc:StreetName', null, clean(p.street)),
    x('cbc:CityName', null, clean(p.city)),
    x('cbc:PostalZone', null, clean(p.postal_code)),
    x('cbc:CountrySubentity', null, country === 'AE' ? clean(p.emirate).toUpperCase() : clean(p.region)),
    x('cac:Country', null, x('cbc:IdentificationCode', null, country)));
}

function party(p: AeParty, opts: { seller: boolean; vat: boolean }) {
  const ep = endpointOf(p);
  const trn = trnOk(p.trn) ? digits(p.trn) : '';
  const tin = opts.seller && !trn ? tinOf(p) : null;
  const legalAttrs = p.legal_type ? {
    schemeAgencyID: p.legal_type,
    schemeAgencyName: p.legal_type === 'TL' ? clean(p.legal_authority) : p.legal_type === 'PAS' ? clean(p.passport_country).toUpperCase() : null
  } : null;
  return x('cac:Party', null,
    ep && x('cbc:EndpointID', { schemeID: ep.scheme }, ep.id),
    x('cac:PartyName', null, x('cbc:Name', null, clean(p.trading_name))),
    address(p),
    opts.vat && trn && x('cac:PartyTaxScheme', null, x('cbc:CompanyID', null, trn), x('cac:TaxScheme', null, x('cbc:ID', null, 'VAT'))),
    tin && x('cac:PartyTaxScheme', null, x('cbc:CompanyID', null, tin), x('cac:TaxScheme', null, x('cbc:ID', null, 'TIN'))),
    x('cac:PartyLegalEntity', null, x('cbc:RegistrationName', null, clean(p.name)), x('cbc:CompanyID', legalAttrs, clean(p.legal_id))),
    x('cac:Contact', null, x('cbc:Name', null, clean(p.contact_name)), x('cbc:Telephone', null, clean(p.phone)), x('cbc:ElectronicMail', null, clean(p.email))));
}

const taxCat = (tag: string, category: AeCategory, rate: number, code?: string | null) => x(tag, null,
  x('cbc:ID', null, category),
  category !== 'O' && category !== 'E' && x('cbc:Percent', null, num(category === 'S' ? rate : 0, 2)),
  category === 'E' && x('cbc:TaxExemptionReasonCode', null, clean(code)),
  x('cac:TaxScheme', null, x('cbc:ID', null, 'VAT')));

export function buildXml(d: AeDoc): string {
  const credit = d.kind === 'credit_note';
  const sb = !!d.self_billing;
  const tt = totals(d);
  const cur = { currencyID: d.currency };
  const aed = d.currency === 'AED';
  const rate = Number(d.fx_rate || 0);
  const lines = d.lines.map(normLine);
  const ids = sb ? IDS.selfbilling : IDS.billing;
  const typeCode = credit ? (sb ? '261' : '381') : sb ? '389' : d.commercial ? '480' : '380';
  const f = d.flags || {};
  const vatOn = !d.commercial;
  const means = clean(d.payment.means) || (clean(d.payment.iban) ? '30' : '1');

  const root = x(credit ? 'CreditNote' : 'Invoice', { xmlns: credit ? NS.credit_note : NS.invoice, 'xmlns:cac': NS.cac, 'xmlns:cbc': NS.cbc },
    x('cbc:CustomizationID', null, ids.customization),
    x('cbc:ProfileID', null, ids.profile),
    x('cbc:ProfileExecutionID', null, flagString(f)),
    x('cbc:ID', null, d.number),
    x('cbc:UUID', null, d.uuid),
    x('cbc:IssueDate', null, d.issue_date),
    !credit && x('cbc:DueDate', null, clean(d.due_date)),
    x(credit ? 'cbc:CreditNoteTypeCode' : 'cbc:InvoiceTypeCode', null, typeCode),
    x('cbc:Note', null, clean(d.note)),
    x('cbc:DocumentCurrencyCode', null, d.currency),
    !aed && x('cbc:TaxCurrencyCode', null, 'AED'),
    x('cbc:BuyerReference', null, clean(d.buyer_reference)),
    d.period && x('cac:InvoicePeriod', null, x('cbc:StartDate', null, d.period.start), x('cbc:EndDate', null, d.period.end)),
    credit && x('cac:DiscrepancyResponse', null, x('cbc:ResponseCode', null, clean(d.credit_reason))),
    x('cac:OrderReference', null, x('cbc:ID', null, clean(d.order_reference))),
    d.preceding && x('cac:BillingReference', null, x('cac:InvoiceDocumentReference', null, x('cbc:ID', null, d.preceding.number), x('cbc:IssueDate', null, d.preceding.date))),
    !aed && rate > 0 && x('cac:AdditionalDocumentReference', null, x('cbc:ID', null, 'AED'), x('cbc:DocumentTypeCode', null, 'aedtotal-incl-vat'),
      x('cbc:DocumentDescription', null, `AED ${amt(tt.gross * rate)}`)),
    x('cac:AccountingSupplierParty', null, party(d.seller, { seller: true, vat: vatOn })),
    x('cac:AccountingCustomerParty', null, party(d.buyer, { seller: false, vat: true })),
    f.free_zone && x('cac:BuyerCustomerParty', null, x('cac:Party', null, x('cac:PartyIdentification', null, x('cbc:ID', null, clean(d.beneficiary_id))))),
    f.agent && x('cac:SellerSupplierParty', null, x('cac:Party', null, x('cac:PartyIdentification', null, x('cbc:ID', null, digits(d.principal_trn))))),
    d.delivery && x('cac:Delivery', null,
      x('cac:DeliveryLocation', null, address({ ...d.delivery, emirate: d.delivery.region }, 'cac:Address')),
      clean(d.incoterms) && x('cac:DeliveryTerms', null, x('cbc:ID', { schemeID: 'Incoterms' }, clean(d.incoterms).toUpperCase()))),
    !(credit && !clean(d.payment.means)) && x('cac:PaymentMeans', null,
      x('cbc:PaymentMeansCode', null, means),
      clean(d.payment.iban) && x('cac:PayeeFinancialAccount', null,
        x('cbc:ID', { schemeID: 'IBAN' }, clean(d.payment.iban).replace(/\s/g, '').toUpperCase()),
        x('cbc:Name', null, clean(d.payment.account_name)))),
    x('cac:PaymentTerms', null, x('cbc:Note', null, clean(d.payment.terms))),
    !aed && rate > 0 && x('cac:TaxExchangeRate', null, x('cbc:SourceCurrencyCode', null, d.currency), x('cbc:TargetCurrencyCode', null, 'AED'),
      x('cbc:CalculationRate', null, num(rate, 6))),
    x('cac:TaxTotal', null,
      x('cbc:TaxAmount', cur, amt(tt.tax)),
      x('cbc:TaxIncludedIndicator', null, 'false'),
      ...tt.groups.map((g) => x('cac:TaxSubtotal', null,
        x('cbc:TaxableAmount', cur, amt(g.base)),
        x('cbc:TaxAmount', cur, amt(g.tax)),
        taxCat('cac:TaxCategory', g.category, g.rate, g.code)))),
    !aed && rate > 0 && x('cac:TaxTotal', null, x('cbc:TaxAmount', { currencyID: 'AED' }, amt(tt.tax * rate))),
    x('cac:LegalMonetaryTotal', null,
      x('cbc:LineExtensionAmount', cur, amt(tt.lines)),
      x('cbc:TaxExclusiveAmount', cur, amt(tt.lines)),
      x('cbc:TaxInclusiveAmount', cur, amt(tt.gross)),
      x('cbc:PayableAmount', cur, amt(tt.gross))),
    ...lines.map((l, i) => {
      const type = d.commercial ? null : (l.item_type || 'S');
      const tax = lineTax(l);
      const net = lineNet(l);
      return x(credit ? 'cac:CreditNoteLine' : 'cac:InvoiceLine', null,
        x('cbc:ID', null, String(i + 1)),
        x(credit ? 'cbc:CreditedQuantity' : 'cbc:InvoicedQuantity', { unitCode: clean(l.unit) || 'C62' }, num(l.quantity)),
        x('cbc:LineExtensionAmount', cur, amt(net)),
        x('cac:Item', null,
          x('cbc:Description', null, clean(l.description) || 'Item'),
          x('cbc:Name', null, (clean(l.name) || clean(l.description) || 'Item').replace(/\s+/g, ' ').slice(0, 200)),
          clean(l.gtin) && x('cac:StandardItemIdentification', null, x('cbc:ID', { schemeID: '0160' }, clean(l.gtin))),
          type && (type === 'S' || type === 'B') && x('cac:AdditionalItemIdentification', null, x('cbc:ID', { schemeID: 'SAC' }, clean(l.sac_code) || 'Service')),
          type && x('cac:CommodityClassification', null,
            l.category === 'AE' && x('cbc:NatureCode', null, clean(l.goods_type)),
            x('cbc:CommodityCode', null, type)),
          type && (type === 'G' || type === 'B') && x('cac:CommodityClassification', null, x('cbc:ItemClassificationCode', { listID: 'HS' }, clean(l.hs_code))),
          taxCat('cac:ClassifiedTaxCategory', l.category, l.rate, l.exemption_code)),
        x('cac:Price', null,
          x('cbc:PriceAmount', cur, num(l.unit_price)),
          x('cbc:BaseQuantity', { unitCode: clean(l.unit) || 'C62' }, '1'),
          x('cac:AllowanceCharge', null, x('cbc:ChargeIndicator', null, 'false'), x('cbc:Amount', cur, '0.00'), x('cbc:BaseAmount', cur, num(l.unit_price)))),
        x('cac:ItemPriceExtension', null,
          x('cbc:Amount', cur, amt(net + tax)),
          l.category !== 'E' && x('cac:TaxTotal', null, x('cbc:TaxAmount', cur, amt(tax)))));
    }));
  return `<?xml version="1.0" encoding="UTF-8"?>\n${write(root!)}\n`;
}

export function build(d: AeDoc): { xml: string; filename: string } {
  const safe = d.number.replace(/[^A-Za-z0-9._-]+/g, '-');
  return { xml: buildXml(d), filename: `${safe}-pint-ae.xml` };
}

// ---------- From the database ----------
// einvoice.uae_data (migration 1031) returns the document, the UAE seller profile, the buyer and the lines with their
// tax category. This turns it into an AeDoc.

export type AeData = {
  kind: 'invoice' | 'credit_note';
  id: string; number: string; uuid: string; issue_date: string; due_date: string | null; currency: string; fx_rate: number | null;
  description: string | null; amount: number; tax_amount: number;
  preceding: { number: string; date: string } | null;
  credit: { amount: number; tax_amount: number; reason: string | null; reason_code: string | null } | null;
  seller: AeParty & { iban?: string | null; account_name?: string | null; payment_terms?: string | null; vat_registered?: boolean | null };
  buyer: AeParty & { buyer_reference?: string | null; treatment?: string | null };
  lines: { description: string; quantity: number; unit_price: number; rate: number | null; category: string | null; exemption_code: string | null;
    item_type?: string | null; hs_code?: string | null; sac_code?: string | null; goods_type?: string | null; gtin?: string | null }[];
};

// The ERP's own categories (einvoice.tax_categories, ZATCA based) mapped to UAE VAT categories
const fromErp = (category: string | null, rate: number): AeCategory => {
  switch ((category || '').toUpperCase()) {
    case 'S': return rate > 0 ? 'S' : 'Z';
    case 'Z': case 'ZC': case 'ZX': case 'K': case 'G': return 'Z';
    case 'E': return 'E';
    case 'O': return 'O';
    case 'AE': case 'RCM': return 'AE';
    default: return rate > 0 ? 'S' : 'Z';
  }
};

export function fromData(data: AeData): AeDoc {
  const treat = data.buyer.treatment || '';
  const commercial = data.seller.vat_registered === false;
  // Lines saved without a tax rate on an invoice that has tax: the rate is the invoice's tax over its lines
  const net = data.lines.reduce((sum, l) => sum + Number(l.quantity) * Number(l.unit_price), 0);
  const allUntaxed = data.lines.every((l) => !l.category && !Number(l.rate));
  const inferred = allUntaxed && net > 0 && Number(data.tax_amount) > 0 ? Math.round(Number(data.tax_amount) / net * 10000) / 100 : 0;
  const toLine = (l: AeData['lines'][number]): AeLine => {
    const rate = Number(l.rate || 0) || (!l.category ? inferred : 0);
    let category = commercial ? 'O' as AeCategory : fromErp(l.category, rate);
    if (!commercial && treat === 'reverse_charge' && rate === 0 && category !== 'E' && category !== 'O') category = 'AE';
    const it = String(l.item_type || '').toUpperCase();
    return { description: l.description, quantity: Number(l.quantity), unit_price: Number(l.unit_price), category, rate: category === 'S' ? rate : 0,
      exemption_code: l.exemption_code, goods_type: l.goods_type || null, gtin: l.gtin || null, hs_code: l.hs_code || null, sac_code: l.sac_code || null,
      item_type: it === 'G' || it === 'B' ? (it as AeItemType) : 'S' };
  };
  let lines = data.lines.map(toLine);
  if (data.kind === 'credit_note' && data.credit) {
    // A credit note has no lines of its own: credit the invoice's VAT groups in proportion
    const net = r2(Number(data.credit.amount) - Number(data.credit.tax_amount));
    const groups = new Map<string, { l: AeLine; base: number }>();
    for (const l of lines) {
      const k = `${l.category}|${l.rate}|${l.exemption_code || ''}`;
      const g = groups.get(k) || { l, base: 0 };
      g.base += lineNet(normLine(l));
      groups.set(k, g);
    }
    const all = Array.from(groups.values());
    const whole = all.reduce((s, g) => s + g.base, 0);
    let left = net;
    const label = `Credit for invoice ${data.preceding?.number || ''}${data.credit.reason ? `: ${data.credit.reason}` : ''}`.trim();
    lines = all.length === 0 ? [{ description: label, quantity: 1, unit_price: net, category: commercial ? 'O' : 'S', rate: commercial ? 0 : 5, item_type: 'S' }]
      : all.map((g, i) => {
        const part = i === all.length - 1 ? r2(left) : r2(whole ? net * g.base / whole : net / all.length);
        left = r2(left - part);
        return { ...g.l, description: label, quantity: 1, unit_price: part };
      });
  }
  const s = data.seller;
  const currency = (data.currency || 'AED').toUpperCase();
  return {
    kind: data.kind, commercial,
    number: data.number, uuid: data.uuid, issue_date: data.issue_date, due_date: data.due_date,
    currency, fx_rate: currency === 'AED' ? null : data.fx_rate,
    flags: { exports: treat === 'export' },
    buyer_reference: data.buyer.buyer_reference || null,
    note: data.kind === 'credit_note' ? data.credit?.reason || null : data.description,
    preceding: data.preceding,
    credit_reason: data.kind === 'credit_note' ? data.credit?.reason_code || 'DL8.61.1.C' : null,
    seller: s, buyer: data.buyer, lines,
    delivery: treat === 'export' ? { street: data.buyer.street, city: data.buyer.city, region: data.buyer.region, country: data.buyer.country } : null,
    payment: { iban: s.iban, account_name: s.account_name, terms: s.payment_terms, means: s.iban ? '30' : null },
    stated_total: data.kind === 'credit_note' ? Number(data.credit?.amount ?? 0) : Number(data.amount)
  };
}
