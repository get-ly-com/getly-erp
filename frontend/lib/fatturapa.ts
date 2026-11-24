// Italian e-invoices (migration 1070): FatturaPA XML in the FPR12 format (B2B, format version 1.2) for the
// Sistema di Interscambio (SDI). Invoices (TD01), credit notes (TD04), debit notes (TD05) and the buyer-side
// self-invoices for foreign purchases (TD17 services from abroad, TD18 intra-EU goods, TD19 goods under art. 17 c.2).
// Browser safe: the E-invoicing page builds the file for the readiness check and downloads, and
// pages/api/einvoice/italy.ts builds the same file to send it through the SDI intermediary.
//
// Follows the Agenzia delle Entrate "Specifiche tecniche" for FatturaPA (schema Schema_VFPR12.xsd, format 1.2.x) and
// the published SDI checks ("Elenco controlli"). The XML is checked against the official XSD by scripts/fatturapa.
// Lines, tax groups and the credit-note split come from lib/en16931 (the same invoice reading every EU format uses);
// this file adds the Italian codes on top: natura N1-N7, esigibilità (split payment), stamp duty (bollo), regime fiscale.

import { fromData as enFromData, type EnCategory, type EnData } from './en16931';

export type TipoDocumento = 'TD01' | 'TD02' | 'TD03' | 'TD04' | 'TD05' | 'TD06' | 'TD16' | 'TD17' | 'TD18' | 'TD19' | 'TD20' | 'TD24' | 'TD25' | 'TD26' | 'TD27' | 'TD28' | 'TD29';

export const DOC_TYPES: { code: TipoDocumento; label: string }[] = [
  { code: 'TD01', label: 'Invoice (fattura)' },
  { code: 'TD02', label: 'Advance or deposit invoice (acconto)' },
  { code: 'TD03', label: 'Advance invoice for professional fees' },
  { code: 'TD04', label: 'Credit note (nota di credito)' },
  { code: 'TD05', label: 'Debit note (nota di debito)' },
  { code: 'TD06', label: 'Professional fee invoice (parcella)' },
  { code: 'TD16', label: 'Reverse charge top-up for a domestic purchase (integrazione)' },
  { code: 'TD17', label: 'Self-invoice for services bought from abroad' },
  { code: 'TD18', label: 'Self-invoice for goods bought from another EU country' },
  { code: 'TD19', label: 'Self-invoice for goods already in Italy bought from a foreign supplier (art. 17 c.2)' },
  { code: 'TD20', label: 'Self-invoice to correct a supplier invoice' },
  { code: 'TD24', label: 'Deferred invoice (fattura differita, art. 21 c.4 a)' },
  { code: 'TD25', label: 'Deferred invoice for triangular sales (art. 21 c.4 b)' },
  { code: 'TD26', label: 'Sale of depreciable goods or internal transfer' },
  { code: 'TD27', label: 'Self-invoice for own use or free gifts' },
  { code: 'TD28', label: 'Purchase from San Marino with VAT (paper invoice)' },
  { code: 'TD29', label: 'Late or wrong invoice reported by the buyer (art. 6 c.8)' }
];

// Natura: why a line has no VAT. The generic N2, N3 and N6 were withdrawn in 2021; only the subcodes are valid.
export const NATURE: { code: string; label: string; bollo: boolean }[] = [
  { code: 'N1', label: 'Excluded under art. 15 (for example costs re-charged in the name of the customer)', bollo: true },
  { code: 'N2.1', label: 'Not subject: services to a foreign business (art. 7 to 7-septies)', bollo: true },
  { code: 'N2.2', label: 'Not subject: other cases (for example flat-rate scheme sellers)', bollo: true },
  { code: 'N3.1', label: 'Not taxable: exports', bollo: false },
  { code: 'N3.2', label: 'Not taxable: intra-EU supply of goods', bollo: false },
  { code: 'N3.3', label: 'Not taxable: sales to San Marino', bollo: false },
  { code: 'N3.4', label: 'Not taxable: treated as exports', bollo: false },
  { code: 'N3.5', label: 'Not taxable: following a declaration of intent (dichiarazione d’intento)', bollo: true },
  { code: 'N3.6', label: 'Not taxable: other operations that do not count towards the plafond', bollo: true },
  { code: 'N4', label: 'Exempt (art. 10)', bollo: true },
  { code: 'N5', label: 'Margin scheme / VAT not shown', bollo: true },
  { code: 'N6.1', label: 'Reverse charge: scrap and recovered materials', bollo: false },
  { code: 'N6.2', label: 'Reverse charge: gold and pure silver', bollo: false },
  { code: 'N6.3', label: 'Reverse charge: subcontracting in construction', bollo: false },
  { code: 'N6.4', label: 'Reverse charge: buildings', bollo: false },
  { code: 'N6.5', label: 'Reverse charge: mobile phones', bollo: false },
  { code: 'N6.6', label: 'Reverse charge: electronic products', bollo: false },
  { code: 'N6.7', label: 'Reverse charge: construction and related services', bollo: false },
  { code: 'N6.8', label: 'Reverse charge: energy sector', bollo: false },
  { code: 'N6.9', label: 'Reverse charge: other cases', bollo: false },
  { code: 'N7', label: 'VAT paid in another EU country (distance sales, telecoms, e-services)', bollo: false }
];
const NATURE_CODES = new Set(NATURE.map((n) => n.code));

export const REGIMES: { code: string; label: string }[] = [
  { code: 'RF01', label: 'Ordinary' }, { code: 'RF02', label: 'Minimum taxpayers (art. 1 c.96-117 L. 244/07)' },
  { code: 'RF04', label: 'Agriculture and fishing' }, { code: 'RF05', label: 'Sale of salts and tobacco' },
  { code: 'RF06', label: 'Matches' }, { code: 'RF07', label: 'Publishing' }, { code: 'RF08', label: 'Public telephone services' },
  { code: 'RF09', label: 'Resale of public transport and parking documents' }, { code: 'RF10', label: 'Entertainment and gaming' },
  { code: 'RF11', label: 'Travel agencies' }, { code: 'RF12', label: 'Agritourism' }, { code: 'RF13', label: 'Door-to-door sales' },
  { code: 'RF14', label: 'Resale of used goods, art and antiques' }, { code: 'RF15', label: 'Auctions of art and antiques' },
  { code: 'RF16', label: 'VAT on cash basis for public bodies' }, { code: 'RF17', label: 'VAT on cash basis (IVA per cassa)' },
  { code: 'RF18', label: 'Other' }, { code: 'RF19', label: 'Flat-rate scheme (regime forfettario)' }, { code: 'RF20', label: 'Cross-border franchise scheme (Directive 2020/285)' }
];

export const PAYMENT_METHODS: { code: string; label: string }[] = [
  { code: 'MP01', label: 'Cash' }, { code: 'MP02', label: 'Cheque' }, { code: 'MP05', label: 'Bank transfer' },
  { code: 'MP08', label: 'Payment card' }, { code: 'MP12', label: 'RIBA' }, { code: 'MP19', label: 'SEPA direct debit' },
  { code: 'MP21', label: 'SEPA B2B direct debit' }, { code: 'MP23', label: 'PagoPA' }
];

// SDI receipts (ricevute e notifiche) and what they mean for the invoice
export const RECEIPTS: Record<string, { label: string; status: SdiStatus; final: boolean }> = {
  RC: { label: 'Delivered to the customer (ricevuta di consegna)', status: 'delivered', final: true },
  MC: { label: 'Could not be delivered. The invoice is valid and waiting in the customer’s area of the tax portal; send them a copy (mancata consegna)', status: 'not_delivered', final: true },
  NS: { label: 'Rejected by SDI (notifica di scarto). Fix it and send it again within 5 days with the same number and date', status: 'rejected', final: true },
  NE: { label: 'Answer from the public body (notifica di esito)', status: 'delivered', final: true },
  DT: { label: 'No answer from the public body within 15 days (decorrenza termini)', status: 'delivered', final: true },
  AT: { label: 'Sent, but could not be delivered to the public body (attestazione)', status: 'not_delivered', final: true }
};
export type SdiStatus = 'queued' | 'sent' | 'delivered' | 'not_delivered' | 'rejected' | 'accepted' | 'refused' | 'failed';

export type ItParty = {
  name?: string | null; first_name?: string | null; last_name?: string | null;
  vat_country?: string | null; vat_id?: string | null; codice_fiscale?: string | null;
  street?: string | null; civic?: string | null; cap?: string | null; city?: string | null; province?: string | null; country?: string | null;
  regime?: string | null;
  rea_office?: string | null; rea_number?: string | null; share_capital?: number | null; sole_shareholder?: 'SU' | 'SM' | null; liquidation?: 'LN' | 'LS' | null;
  phone?: string | null; email?: string | null;
};

export type ItLine = { description: string; quantity: number; unit_price: number; rate: number; natura?: string | null; rif_norm?: string | null };

export type ItDoc = {
  type: TipoDocumento;
  number: string; date: string; currency: string;
  seller: ItParty; buyer: ItParty;
  // Who sends the file to SDI: the seller itself, or for self-invoices (TD16-TD20) the Italian buyer
  transmitter: { country: string; code: string };
  progressive: string;
  recipient_code: string; pec?: string | null;
  lines: ItLine[];
  esigibilita: 'I' | 'D' | 'S';
  bollo: boolean;
  causale?: string | null;
  linked?: { number: string; date?: string | null } | null;
  order_ref?: string | null;
  payment: { method: string; iban?: string | null; bic?: string | null; bank?: string | null; due_date?: string | null } | null;
  stated_total?: number | null;
};

// ---------- Numbers ----------

const r2 = (n: number) => (Math.sign(n) * Math.round(Math.abs(n) * 100 + 1e-9)) / 100;
const a2 = (n: number) => { const s = r2(n).toFixed(2); return s === '-0.00' ? '0.00' : s; };
// PrezzoUnitario: 2 to 8 decimals; Quantita: 2 to 8 decimals, never negative
const a8 = (n: number) => {
  let s = (Math.round(n * 1e8) / 1e8).toFixed(8).replace(/0+$/, '');
  const dec = s.split('.')[1] || '';
  if (dec.length < 2) s = Number(s).toFixed(2);
  return s === '-0.00' ? '0.00' : s;
};
const rate2 = (n: number) => Number(n).toFixed(2);
export const BOLLO_THRESHOLD = 77.47;
export const BOLLO_AMOUNT = 2;

// A negative line keeps a positive quantity (Quantita cannot be negative) and gets a negative price
const normLine = (l: ItLine): ItLine => (l.quantity < 0 ? { ...l, quantity: -l.quantity, unit_price: -l.unit_price } : l);
export const lineTotal = (l: ItLine) => r2(normLine(l).quantity * normLine(l).unit_price);

export type ItGroup = { rate: number; natura: string | null; base: number; tax: number; rif_norm: string | null };
export type ItTotals = { groups: ItGroup[]; base: number; tax: number; total: number; bolloBase: number; payable: number };

export function totals(d: ItDoc): ItTotals {
  const map = new Map<string, ItGroup>();
  for (const l of d.lines) {
    const natura = l.rate > 0 ? null : (l.natura || null);
    const k = `${l.rate}|${natura || ''}`;
    const g = map.get(k) || { rate: l.rate, natura, base: 0, tax: 0, rif_norm: null };
    g.base = r2(g.base + lineTotal(l));
    if (!g.rif_norm && l.rif_norm) g.rif_norm = l.rif_norm;
    map.set(k, g);
  }
  const groups = Array.from(map.values()).map((g) => ({ ...g, tax: r2(g.base * g.rate / 100) }));
  const base = r2(groups.reduce((s, g) => s + g.base, 0));
  const tax = r2(groups.reduce((s, g) => s + g.tax, 0));
  const total = r2(base + tax);
  const bolloBase = r2(groups.filter((g) => g.natura && NATURE.find((n) => n.code === g.natura)?.bollo).reduce((s, g) => s + g.base, 0));
  // With split payment the customer pays the VAT straight to the state, so the seller is paid the net amount
  return { groups, base, tax, total, bolloBase, payable: d.esigibilita === 'S' ? base : total };
}

// Stamp duty (imposta di bollo, DPR 642/72): EUR 2 on invoices whose amounts without VAT exceed EUR 77.47, except
// exports, intra-EU supplies, sales to San Marino and reverse-charge lines.
export const bolloDue = (d: Pick<ItDoc, 'lines' | 'esigibilita'>) => totals({ ...(d as ItDoc), esigibilita: d.esigibilita }).bolloBase > BOLLO_THRESHOLD;

// ---------- Identifiers ----------

const blank = (v?: string | null) => !v || !String(v).trim();
const clean = (v?: string | null) => (v == null ? '' : String(v).trim().replace(/\s+/g, ' '));

// Partita IVA: 11 digits, the last is a check digit (Luhn style)
export function pivaOk(v?: string | null): boolean {
  const s = (v || '').replace(/\s/g, '').replace(/^IT/i, '');
  if (!/^\d{11}$/.test(s) || /^0{11}$/.test(s)) return false;
  let sum = 0;
  for (let i = 0; i < 10; i++) {
    let d = Number(s[i]);
    if (i % 2 === 1) { d *= 2; if (d > 9) d -= 9; }
    sum += d;
  }
  return (10 - (sum % 10)) % 10 === Number(s[10]);
}

const CF_ODD: Record<string, number> = { 0: 1, 1: 0, 2: 5, 3: 7, 4: 9, 5: 13, 6: 15, 7: 17, 8: 19, 9: 21, A: 1, B: 0, C: 5, D: 7, E: 9, F: 13, G: 15, H: 17, I: 19, J: 21,
  K: 2, L: 4, M: 18, N: 20, O: 11, P: 3, Q: 6, R: 8, S: 12, T: 14, U: 16, V: 10, W: 22, X: 25, Y: 24, Z: 23 };
// Codice fiscale: 16 characters for people (with a check letter), or 11 digits for companies (same as a partita IVA)
export function cfOk(v?: string | null): boolean {
  const s = (v || '').replace(/\s/g, '').toUpperCase();
  if (/^\d{11}$/.test(s)) return pivaOk(s);
  if (!/^[A-Z]{6}[0-9LMNPQRSTUV]{2}[A-Z][0-9LMNPQRSTUV]{2}[A-Z][0-9LMNPQRSTUV]{3}[A-Z]$/.test(s)) return false;
  let sum = 0;
  for (let i = 0; i < 15; i++) {
    const c = s[i];
    sum += i % 2 === 0 ? CF_ODD[c] : (/\d/.test(c) ? Number(c) : c.charCodeAt(0) - 65);
  }
  return String.fromCharCode(65 + (sum % 26)) === s[15];
}

export const recipientOk = (v?: string | null) => /^[A-Z0-9]{7}$/.test((v || '').trim().toUpperCase());
const pecOk = (v?: string | null) => /^[^@\s]+@[^@\s]+\.[^@\s]{2,}$/.test((v || '').trim());
const isIt = (p: ItParty) => (clean(p.country) || 'IT').toUpperCase() === 'IT';
const SELF = new Set<TipoDocumento>(['TD16', 'TD17', 'TD18', 'TD19', 'TD20', 'TD27', 'TD28', 'TD29']);
export const isSelfInvoice = (t: TipoDocumento) => SELF.has(t);

// ---------- What is missing ----------

export type ItGap = { field: string; who: 'seller' | 'buyer' | 'document' | 'line'; label: string; check?: string };
export type ItCheck = { ok: boolean; missing: ItGap[]; warnings: string[] };

export function check(d: ItDoc, today = new Date().toISOString().slice(0, 10)): ItCheck {
  const missing: ItGap[] = [];
  const warnings: string[] = [];
  const need = (cond: boolean, who: ItGap['who'], field: string, label: string, code?: string) => { if (cond) missing.push({ who, field, label, check: code }); };
  const s = d.seller, b = d.buyer;
  const self = isSelfInvoice(d.type);
  // On a self-invoice the Italian company is the buyer (cessionario) and the foreign supplier the seller
  const me = self ? b : s;
  const mine = (who: 'seller' | 'buyer') => (self ? (who === 'buyer' ? 'Your' : 'The supplier’s') : (who === 'seller' ? 'Your' : 'The customer’s'));
  const meWho: 'seller' | 'buyer' = self ? 'buyer' : 'seller';

  need(blank(me.name) && (blank(me.first_name) || blank(me.last_name)), meWho, 'name', 'Your company name (or first and last name for a sole trader)');
  need(!pivaOk(me.vat_id), meWho, 'vat_id', blank(me.vat_id) ? 'Your partita IVA (11 digits)' : 'Your partita IVA is not valid. Check the 11 digits', '00300');
  need(!blank(me.codice_fiscale) && !cfOk(me.codice_fiscale), meWho, 'codice_fiscale', 'Your codice fiscale is not valid', '00301');
  need(!self && blank(s.regime), 'seller', 'regime', 'Your tax regime (regime fiscale), usually RF01 ordinary');
  need(blank(me.street), meWho, 'street', 'Your street address');
  need(!/^\d{5}$/.test(clean(me.cap)), meWho, 'cap', 'Your postal code (CAP, 5 digits)');
  need(blank(me.city), meWho, 'city', 'Your town (comune)');
  need(!/^[A-Z]{2}$/.test(clean(me.province).toUpperCase()), meWho, 'province', 'Your province, two letters like MI or RM');
  if (!self && blank(s.rea_number) && blank(s.first_name)) warnings.push('Companies listed in the business register must show their REA number (art. 2250 of the Civil Code). Add it in the company details.');

  const other = self ? s : b;
  const otherWho: 'seller' | 'buyer' = self ? 'seller' : 'buyer';
  need(blank(other.name) && (blank(other.first_name) || blank(other.last_name)), otherWho, 'name', `${mine(otherWho)} name`);
  need(blank(other.street), otherWho, 'street', `${mine(otherWho)} street address`);
  need(blank(other.city), otherWho, 'city', `${mine(otherWho)} town`);
  if (isIt(other)) {
    need(!/^\d{5}$/.test(clean(other.cap)), otherWho, 'cap', `${mine(otherWho)} postal code (CAP, 5 digits)`);
    // 00417: an Italian customer needs a partita IVA or a codice fiscale
    need(blank(other.vat_id) && blank(other.codice_fiscale), otherWho, 'vat_id', `${mine(otherWho)} partita IVA, or codice fiscale for a private customer`, '00417');
    need(!blank(other.vat_id) && !pivaOk(other.vat_id), otherWho, 'vat_id', `${mine(otherWho)} partita IVA is not valid`, '00305');
    need(!blank(other.codice_fiscale) && !cfOk(other.codice_fiscale), otherWho, 'codice_fiscale', `${mine(otherWho)} codice fiscale is not valid`, '00306');
  } else {
    need(blank(other.vat_id) && !self, otherWho, 'vat_id', `${mine(otherWho)} VAT or tax number in their country (for a private person abroad use their country code and 99999999999)`);
    need(blank(other.vat_id) && self, otherWho, 'vat_id', 'The foreign supplier’s VAT number');
  }
  if (self && isIt(s)) need(true, 'seller', 'country', 'This self-invoice is for a supplier outside Italy. Check the supplier’s country', d.type === 'TD16' || d.type === 'TD20' || d.type === 'TD27' ? undefined : '00473');
  if (self && pivaOk(s.vat_id) && clean(s.vat_id) === clean(b.vat_id) && d.type !== 'TD27') need(true, 'seller', 'vat_id', 'Supplier and buyer cannot be the same company on a self-invoice', '00471');

  // Where SDI delivers the file
  const rc = clean(d.recipient_code).toUpperCase();
  if (!self) {
    if (!isIt(b)) need(rc !== 'XXXXXXX', 'buyer', 'recipient_code', 'Customers abroad use the code XXXXXXX', '00313');
    else {
      need(!recipientOk(rc), 'buyer', 'recipient_code', 'The customer’s 7-character recipient code (codice destinatario), or 0000000 if they have none', '00311');
      need(rc === 'XXXXXXX', 'buyer', 'recipient_code', 'XXXXXXX is only for customers abroad', '00313');
      if (!blank(d.pec) && !pecOk(d.pec)) need(true, 'buyer', 'pec', 'The customer’s PEC address does not look right');
      if (rc === '0000000' && blank(d.pec)) warnings.push('No recipient code or PEC: the invoice will be waiting in the customer’s area of the tax portal. Give them a copy (PDF or paper) too.');
    }
  }

  // Lines and VAT
  need(d.lines.length === 0, 'document', 'lines', 'At least one line');
  d.lines.forEach((l, i) => {
    const n = `Line ${i + 1}`;
    if (l.rate === 0) need(blank(l.natura), 'line', `natura.${i}`, `${n}: choose why there is no VAT (natura code)`, '00400');
    if (l.rate > 0 && !blank(l.natura)) need(true, 'line', `natura.${i}`, `${n}: a line with VAT cannot have a natura code`, '00401');
    if (!blank(l.natura) && !NATURE_CODES.has(String(l.natura))) need(true, 'line', `natura.${i}`, `${n}: ${l.natura} is not a valid natura code. Use the subcodes like N2.1 or N6.9`, '00445');
    if (l.rate > 0 && ![4, 5, 10, 22].includes(Number(l.rate))) warnings.push(`${n}: ${l.rate}% is not an Italian VAT rate (4, 5, 10 or 22).`);
  });
  const t = totals(d);
  const hasN6 = t.groups.some((g) => g.natura?.startsWith('N6'));
  if (d.esigibilita === 'S' && hasN6) need(true, 'document', 'esigibilita', 'Split payment cannot be used with reverse charge lines', '00420');
  if (d.esigibilita === 'S' && t.tax === 0) need(true, 'document', 'esigibilita', 'Split payment needs at least one line with VAT');
  if (hasN6 && !self) {
    need(isIt(b) && blank(b.vat_id), 'buyer', 'vat_id', 'Reverse charge needs the customer’s partita IVA');
    if (!isIt(b)) warnings.push('Reverse charge N6 codes are for Italian customers. For a business customer abroad use N2.1 (services) or N3.2 (goods within the EU).');
  }
  if (t.bolloBase > BOLLO_THRESHOLD && !d.bollo) need(true, 'document', 'bollo', `Stamp duty: amounts without VAT are over EUR ${BOLLO_THRESHOLD.toFixed(2)}, so the invoice needs the EUR 2.00 virtual stamp (bollo virtuale)`);
  if (d.bollo && t.bolloBase <= BOLLO_THRESHOLD) warnings.push('The stamp duty is marked, but the amounts without VAT are not over EUR 77.47, so it is not due.');

  // Document
  need(!/\d/.test(d.number), 'document', 'number', 'The invoice number must contain at least one digit', '00425');
  need(d.number.length > 20, 'document', 'number', 'The invoice number can be at most 20 characters');
  need(!/^\d{4}-\d{2}-\d{2}$/.test(d.date), 'document', 'date', 'The invoice date');
  need(/^\d{4}-\d{2}-\d{2}$/.test(d.date) && d.date > today, 'document', 'date', 'The invoice date cannot be in the future', '00403');
  need((d.type === 'TD04' || d.type === 'TD05') && !d.linked, 'document', 'linked', 'The invoice this note corrects');
  need(d.linked != null && !!d.linked.date && d.linked.date > d.date, 'document', 'linked', 'The corrected invoice must be dated on or before this note', '00418');
  need(t.total < 0 && d.type !== 'TD04', 'document', 'total', 'The total is negative. Issue a credit note (TD04) instead');
  if (d.payment?.iban && !/^[A-Z]{2}\d{2}[A-Z0-9]{11,30}$/.test(d.payment.iban.replace(/\s/g, '').toUpperCase())) need(true, 'seller', 'iban', 'Your IBAN is not valid');
  if (d.currency !== 'EUR') warnings.push('The amounts will be in ' + d.currency + '. SDI accepts it, but VAT must also be worked out in euro for your books.');
  if (d.stated_total != null && Math.abs(r2(d.stated_total) - t.total) >= 0.01) {
    warnings.push(`The e-invoice works out VAT per rate, so its total is ${t.total.toFixed(2)} instead of ${Number(d.stated_total).toFixed(2)} on the invoice.`);
  }
  const seen = new Set<string>();
  const unique = missing.filter((m) => { const k = `${m.who}.${m.field}`; if (seen.has(k)) return false; seen.add(k); return true; });
  return { ok: unique.length === 0, missing: unique, warnings };
}

// ---------- XML ----------

type Node = { n: string; a?: Record<string, string>; c: (Node | string)[] };
const esc = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
// FatturaPA text fields take Latin characters (Basic Latin and Latin-1); anything else is replaced
const latin = (s: string) => s.normalize('NFC').replace(/[‘’]/g, '\'').replace(/[“”]/g, '"').replace(/[–—]/g, '-')
  .replace(/[^ -~ -ÿ]/g, '');
function x(n: string, a: Record<string, string> | null, ...kids: (Node | string | number | null | undefined | false)[]): Node | null {
  const c: (Node | string)[] = [];
  for (const k of kids) {
    if (k === null || k === undefined || k === false) continue;
    if (typeof k === 'number') c.push(String(k));
    else if (typeof k === 'string') { const v = latin(k).trim(); if (v !== '') c.push(v); }
    else c.push(k);
  }
  if (c.length === 0) return null;
  return { n, a: a || undefined, c };
}
function write(node: Node, depth = 0): string {
  const pad = '  '.repeat(depth);
  const attrs = Object.entries(node.a || {}).map(([k, v]) => ` ${k}="${esc(v).replace(/"/g, '&quot;')}"`).join('');
  if (node.c.length === 1 && typeof node.c[0] === 'string') return `${pad}<${node.n}${attrs}>${esc(node.c[0])}</${node.n}>`;
  return `${pad}<${node.n}${attrs}>\n${node.c.map((k) => (typeof k === 'string' ? `${pad}  ${esc(k)}` : write(k, depth + 1))).join('\n')}\n${pad}</${node.n}>`;
}
const cut = (v: string | null | undefined, max: number) => clean(v).slice(0, max);
// Telefono: 5 to 12 characters
const phone = (v?: string | null) => { const s = clean(v).replace(/[^\d+]/g, ''); return s.length >= 5 ? s.slice(0, 12) : null; };

function idFiscale(p: ItParty) {
  if (blank(p.vat_id)) return null;
  const country = (clean(p.vat_country) || clean(p.country) || 'IT').toUpperCase();
  const code = clean(p.vat_id).replace(/\s/g, '').toUpperCase().replace(new RegExp(`^${country}`), '');
  return x('IdFiscaleIVA', null, x('IdPaese', null, country), x('IdCodice', null, code.slice(0, 28)));
}
function anagrafica(p: ItParty) {
  return !blank(p.name)
    ? x('Anagrafica', null, x('Denominazione', null, cut(p.name, 80)))
    : x('Anagrafica', null, x('Nome', null, cut(p.first_name, 60)), x('Cognome', null, cut(p.last_name, 60)));
}
function sede(p: ItParty) {
  const it = isIt(p);
  return x('Sede', null,
    x('Indirizzo', null, cut(p.street, 60)),
    x('NumeroCivico', null, cut(p.civic, 8)),
    // Addresses abroad have no Italian CAP: SDI expects 00000
    x('CAP', null, it ? clean(p.cap) : (/^\d{5}$/.test(clean(p.cap)) ? clean(p.cap) : '00000')),
    x('Comune', null, cut(p.city, 60)),
    it && x('Provincia', null, clean(p.province).toUpperCase()),
    x('Nazione', null, (clean(p.country) || 'IT').toUpperCase()));
}

export function build(d: ItDoc): { xml: string; filename: string } {
  const t = totals(d);
  const self = isSelfInvoice(d.type);
  const s = d.seller, b = d.buyer;
  const lines = d.lines.map(normLine);
  const causali: string[] = [];
  const text = clean(d.causale);
  for (let i = 0; i < text.length && causali.length < 5; i += 200) causali.push(text.slice(i, i + 200));
  const pay = d.payment;
  const rc = self ? (recipientOk(d.recipient_code) ? clean(d.recipient_code).toUpperCase() : '0000000') : clean(d.recipient_code).toUpperCase();
  const root = x('p:FatturaElettronica', {
    versione: 'FPR12',
    'xmlns:ds': 'http://www.w3.org/2000/09/xmldsig#',
    'xmlns:p': 'http://ivaservizi.agenziaentrate.gov.it/docs/xsd/fatture/v1.2',
    'xmlns:xsi': 'http://www.w3.org/2001/XMLSchema-instance',
    'xsi:schemaLocation': 'http://ivaservizi.agenziaentrate.gov.it/docs/xsd/fatture/v1.2 http://www.fatturapa.gov.it/export/fatturazione/sdi/fatturapa/v1.2/Schema_del_file_xml_FatturaPA_versione_1.2.xsd'
  },
    x('FatturaElettronicaHeader', null,
      x('DatiTrasmissione', null,
        x('IdTrasmittente', null, x('IdPaese', null, d.transmitter.country), x('IdCodice', null, d.transmitter.code)),
        x('ProgressivoInvio', null, d.progressive),
        x('FormatoTrasmissione', null, 'FPR12'),
        x('CodiceDestinatario', null, rc),
        !self && rc === '0000000' && !blank(d.pec) && x('PECDestinatario', null, clean(d.pec))),
      x('CedentePrestatore', null,
        x('DatiAnagrafici', null,
          idFiscale(s),
          isIt(s) && x('CodiceFiscale', null, clean(s.codice_fiscale).toUpperCase()),
          anagrafica(s),
          // A foreign supplier on a self-invoice is in the ordinary regime as far as SDI is concerned
          x('RegimeFiscale', null, self ? 'RF18' : clean(s.regime) || 'RF01')),
        sede(s),
        !self && !blank(s.rea_office) && !blank(s.rea_number) && x('IscrizioneREA', null,
          x('Ufficio', null, clean(s.rea_office).toUpperCase()),
          x('NumeroREA', null, cut(s.rea_number, 20)),
          s.share_capital != null && Number(s.share_capital) > 0 && x('CapitaleSociale', null, a2(Number(s.share_capital))),
          s.sole_shareholder && x('SocioUnico', null, s.sole_shareholder),
          x('StatoLiquidazione', null, s.liquidation || 'LN')),
        !self && x('Contatti', null, x('Telefono', null, phone(s.phone)), x('Email', null, /^.+@.+\..+$/.test(clean(s.email)) ? cut(s.email, 256) : null))),
      x('CessionarioCommittente', null,
        x('DatiAnagrafici', null,
          idFiscale(b),
          isIt(b) && !blank(b.codice_fiscale) && x('CodiceFiscale', null, clean(b.codice_fiscale).toUpperCase()),
          anagrafica(b)),
        sede(b))),
    x('FatturaElettronicaBody', null,
      x('DatiGenerali', null,
        x('DatiGeneraliDocumento', null,
          x('TipoDocumento', null, d.type),
          x('Divisa', null, d.currency),
          x('Data', null, d.date),
          x('Numero', null, d.number),
          d.bollo && x('DatiBollo', null, x('BolloVirtuale', null, 'SI'), x('ImportoBollo', null, a2(BOLLO_AMOUNT))),
          x('ImportoTotaleDocumento', null, a2(t.total)),
          ...causali.map((c) => x('Causale', null, c))),
        !blank(d.order_ref) && x('DatiOrdineAcquisto', null, x('IdDocumento', null, cut(d.order_ref, 20))),
        d.linked && x('DatiFattureCollegate', null, x('IdDocumento', null, cut(d.linked.number, 20)), d.linked.date && x('Data', null, d.linked.date))),
      x('DatiBeniServizi', null,
        ...lines.map((l, i) => x('DettaglioLinee', null,
          x('NumeroLinea', null, String(i + 1)),
          x('Descrizione', null, cut(l.description, 1000) || 'Articolo'),
          x('Quantita', null, a8(l.quantity)),
          x('PrezzoUnitario', null, a8(l.unit_price)),
          x('PrezzoTotale', null, a2(lineTotal(l))),
          x('AliquotaIVA', null, rate2(l.rate)),
          l.rate === 0 && x('Natura', null, clean(l.natura))),
        ),
        ...t.groups.map((g) => x('DatiRiepilogo', null,
          x('AliquotaIVA', null, rate2(g.rate)),
          g.natura && x('Natura', null, g.natura),
          x('ImponibileImporto', null, a2(g.base)),
          x('Imposta', null, a2(g.tax)),
          // Esigibilità only applies to lines with VAT
          g.rate > 0 && x('EsigibilitaIVA', null, d.esigibilita),
          g.natura && x('RiferimentoNormativo', null, cut(g.rif_norm || NATURE.find((n) => n.code === g.natura)?.label || g.natura, 100))))),
      !self && pay && t.payable > 0 && x('DatiPagamento', null,
        x('CondizioniPagamento', null, 'TP02'),
        x('DettaglioPagamento', null,
          x('ModalitaPagamento', null, pay.method || 'MP05'),
          pay.due_date && x('DataScadenzaPagamento', null, pay.due_date),
          x('ImportoPagamento', null, a2(t.payable)),
          x('IstitutoFinanziario', null, cut(pay.bank, 80)),
          pay.iban && x('IBAN', null, pay.iban.replace(/\s/g, '').toUpperCase()),
          pay.iban && pay.bic && /^[A-Z]{6}[A-Z2-9][A-NP-Z0-9]([A-Z0-9]{3})?$/.test(pay.bic.toUpperCase()) && x('BIC', null, pay.bic.toUpperCase())))));
  const xml = `<?xml version="1.0" encoding="UTF-8"?>\n${write(root!)}\n`;
  return { xml, filename: `${d.transmitter.country}${d.transmitter.code}_${d.progressive.slice(-5).padStart(5, '0')}.xml` };
}

// File progressive for downloads: 5 characters from the document id, so the same document always gets the same name
export function progressiveFor(id: string): string {
  let h = 0;
  for (const c of id) h = (h * 31 + c.charCodeAt(0)) >>> 0;
  return (h % 60466176).toString(36).toUpperCase().padStart(5, '0');
}

// ---------- From the database ----------
// einvoice.it_data (migration 1070) returns what einvoice.eu_data returns (document, lines, buyer) plus the
// Italian company profile and the customer's SDI details. Lines carry their natura code in exemption_code.

export type ItProfile = {
  legal_name?: string | null; first_name?: string | null; last_name?: string | null;
  vat_id?: string | null; codice_fiscale?: string | null; regime?: string | null;
  street?: string | null; civic?: string | null; cap?: string | null; city?: string | null; province?: string | null;
  rea_office?: string | null; rea_number?: string | null; share_capital?: number | null; sole_shareholder?: 'SU' | 'SM' | null; liquidation?: 'LN' | 'LS' | null;
  phone?: string | null; email?: string | null; iban?: string | null; bic?: string | null; bank_name?: string | null;
  payment_method?: string | null; esigibilita?: 'I' | 'D' | null; default_natura?: string | null; bollo_mode?: 'auto' | 'never' | null;
};
export type ItBuyer = {
  recipient_code?: string | null; pec?: string | null; codice_fiscale?: string | null; province?: string | null; civic?: string | null;
  split_payment?: boolean | null; reverse_natura?: string | null; first_name?: string | null; last_name?: string | null;
};
export type ItData = EnData & { id: string; it: ItProfile | null; it_buyer: ItBuyer | null; progressive?: string | null };

// Which natura applies when a line has no VAT and no code was chosen for its tax rate
function naturaFor(cat: EnCategory, buyerIt: boolean, buyer: ItBuyer | null, profile: ItProfile | null, explicit?: string | null): string | null {
  if (explicit && /^N\d/.test(explicit)) return explicit;
  switch (cat) {
    case 'K': return 'N3.2';
    case 'G': return 'N3.1';
    case 'AE': return buyerIt ? (buyer?.reverse_natura || 'N6.9') : 'N2.1';
    case 'E': return 'N4';
    case 'O': return buyerIt ? 'N2.2' : 'N2.1';
    default: return profile?.default_natura || null;
  }
}

export function fromData(data: ItData, opts: { progressive?: string; today?: string } = {}): ItDoc {
  const en = enFromData(data);
  const p = data.it || {};
  const ib = data.it_buyer || {};
  const buyerCountry = (data.buyer.country || 'IT').toUpperCase();
  const buyerIt = buyerCountry === 'IT';
  const sellerVat = clean(p.vat_id || data.seller.vat_id).replace(/^IT/i, '');
  const lines: ItLine[] = en.lines.map((l) => {
    const rate = l.category === 'S' ? Number(l.rate) : 0;
    return { description: l.description, quantity: l.quantity, unit_price: l.unit_price, rate,
      natura: rate > 0 ? null : naturaFor(l.category, buyerIt, ib, p, l.exemption_code), rif_norm: /^N\d/.test(l.exemption_code || '') ? l.exemption_reason || null : null };
  });
  const draft: ItDoc = {
    type: data.kind === 'credit_note' ? 'TD04' : 'TD01',
    number: data.number,
    date: data.issue_date,
    currency: (data.currency || 'EUR').toUpperCase(),
    seller: {
      name: p.first_name && p.last_name && !p.legal_name ? null : (p.legal_name || data.seller.name), first_name: p.first_name, last_name: p.last_name,
      vat_country: 'IT', vat_id: sellerVat, codice_fiscale: p.codice_fiscale || sellerVat, regime: p.regime || 'RF01',
      street: p.street || data.seller.street, civic: p.civic, cap: p.cap || data.seller.postal_code, city: p.city || data.seller.city, province: p.province, country: 'IT',
      rea_office: p.rea_office, rea_number: p.rea_number, share_capital: p.share_capital, sole_shareholder: p.sole_shareholder, liquidation: p.liquidation,
      phone: p.phone || data.seller.phone, email: p.email || data.seller.email
    },
    buyer: {
      name: ib.first_name && ib.last_name ? null : data.buyer.name, first_name: ib.first_name, last_name: ib.last_name,
      vat_country: buyerCountry, vat_id: data.buyer.vat_id, codice_fiscale: ib.codice_fiscale,
      street: data.buyer.street, civic: ib.civic, cap: data.buyer.postal_code, city: data.buyer.city, province: ib.province, country: buyerCountry
    },
    transmitter: { country: 'IT', code: clean(p.codice_fiscale || sellerVat).toUpperCase() || '00000000000' },
    progressive: opts.progressive || data.progressive || progressiveFor(data.id || data.number),
    recipient_code: buyerIt ? (clean(ib.recipient_code).toUpperCase() || (ib.pec ? '0000000' : '')) : 'XXXXXXX',
    pec: ib.pec || null,
    lines,
    esigibilita: ib.split_payment ? 'S' : (p.esigibilita || 'I'),
    bollo: false,
    causale: data.kind === 'credit_note' ? data.credit?.reason || null : data.description,
    linked: data.preceding ? { number: data.preceding.number, date: data.preceding.date } : null,
    payment: data.kind === 'credit_note' ? null : { method: p.payment_method || 'MP05', iban: p.iban || data.seller.iban, bic: p.bic || data.seller.bic, bank: p.bank_name, due_date: data.due_date },
    stated_total: en.stated_total
  };
  draft.bollo = p.bollo_mode !== 'never' && bolloDue(draft);
  return draft;
}

// ---------- Self-invoices (TD17, TD18, TD19) ----------
// For a purchase from a foreign supplier the Italian buyer issues the document to itself through SDI, with the
// supplier as cedente and itself as cessionario, and the Italian VAT on it (reverse charge). This replaced the
// esterometro for purchases from 1 July 2022.

export function selfInvoice(input: {
  type: 'TD17' | 'TD18' | 'TD19'; number: string; date: string; currency?: string;
  supplier: ItParty; me: ItParty; progressive: string; supplier_invoice: { number: string; date: string };
  lines: ItLine[]; recipient_code?: string | null;
}): ItDoc {
  return {
    type: input.type, number: input.number, date: input.date, currency: input.currency || 'EUR',
    seller: input.supplier, buyer: { ...input.me, country: 'IT', vat_country: 'IT' },
    transmitter: { country: 'IT', code: clean(input.me.codice_fiscale || input.me.vat_id).toUpperCase() },
    progressive: input.progressive, recipient_code: input.recipient_code || '0000000',
    lines: input.lines, esigibilita: 'I', bollo: false,
    causale: `Integrazione fattura ${input.supplier_invoice.number} del ${input.supplier_invoice.date}`,
    linked: { number: input.supplier_invoice.number, date: input.supplier_invoice.date }, payment: null
  };
}

// ---------- Reading SDI receipts ----------
// SDI receipts are small XML files (RicevutaConsegna, NotificaScarto, NotificaMancataConsegna, NotificaEsito ...).
// Intermediaries pass them on as XML or JSON; this reads the parts the status needs.
export function readReceipt(xml: string): { type: string | null; sdi_id: string | null; at: string | null; outcome: string | null; errors: { code: string; text: string }[] } {
  const pick = (re: RegExp) => { const m = re.exec(xml); return m ? m[1].trim() : null; };
  const root = pick(/<(?:[\w-]+:)?(RicevutaConsegna|NotificaScarto|NotificaMancataConsegna|NotificaEsito|NotificaDecorrenzaTermini|AttestazioneTrasmissioneFattura)\b/);
  const type = root ? ({ RicevutaConsegna: 'RC', NotificaScarto: 'NS', NotificaMancataConsegna: 'MC', NotificaEsito: 'NE', NotificaDecorrenzaTermini: 'DT', AttestazioneTrasmissioneFattura: 'AT' } as Record<string, string>)[root] : null;
  const errors: { code: string; text: string }[] = [];
  const re = /<Errore>\s*<Codice>([^<]+)<\/Codice>\s*<Descrizione>([^<]*)<\/Descrizione>/g;
  let m: RegExpExecArray | null;
  while ((m = re.exec(xml))) errors.push({ code: m[1].trim(), text: m[2].trim() });
  return { type, sdi_id: pick(/<IdentificativoSdI>([^<]+)</), at: pick(/<DataOraRicezione>([^<]+)</) || pick(/<DataOraConsegna>([^<]+)</), outcome: pick(/<Esito>([^<]+)</), errors };
}
