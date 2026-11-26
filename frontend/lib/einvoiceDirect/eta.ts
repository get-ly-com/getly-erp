import { createHash } from 'crypto';

// Egypt, Egyptian Tax Authority (ETA) e-invoicing, document type version 1.0.
// Sources (SDK at https://sdk.invoicing.eta.gov.eg, checked Nov 2026):
//   /api/01-login-as-taxpayer-system/       token: POST {id}/connect/token, client_credentials
//   /einvoicingapi/01-submit-documents/     POST {api}/api/v1.0/documentsubmissions
//   /einvoicingapi/09, 10                   GET documents/{uuid}/raw and /details
//   /documents/invoice-v1-0/                document structure (field casing as in the samples:
//                                           internalID, branchID, signatureType)
//   /document-validation-rules/, /codes/tax-types/   line and total formulas, T1 subtypes
//   /document-serialization-approach/       the canonical string that is hashed and signed
//   /signature-creation/                    CAdES-BES over SHA-256 of that string (see cades.ts)
// The serializer is checked against ETA's own test vector: /files/one-doc.json serialises to
// /files/one-doc-serialized.json.txt, whose SHA-256 (d43fae25...3c2651) is the messageDigest in
// the sample signature /files/one-doc-I.json (scripts/test-eta-etims.mjs).
// Numbers are kept as fixed-decimal text from start to finish: the serialised form uses each value
// exactly as written in the JSON, so 947.00 must not turn into 947 on the way.
// Server only.

export type EtaEnv = 'sandbox' | 'production';

export const ETA_HOSTS: Record<EtaEnv, { id: string; api: string; portal: string }> = {
  sandbox: { id: 'https://id.preprod.eta.gov.eg', api: 'https://api.preprod.invoicing.eta.gov.eg', portal: 'https://preprod.invoicing.eta.gov.eg' },
  production: { id: 'https://id.eta.gov.eg', api: 'https://api.invoicing.eta.gov.eg', portal: 'https://invoicing.eta.gov.eg' }
};

// ---------- numbers that keep their text

export class Num {
  constructor(public readonly text: string) {}
  get value() { return Number(this.text); }
}
const round = (n: number, dp: number) => {
  const f = 10 ** dp;
  return Math.round((n + Math.sign(n) * Number.EPSILON) * f) / f;
};
export const num = (n: number, dp = 5) => new Num(round(n, dp).toFixed(dp));

type Json = string | Num | number | boolean | null | undefined | Json[] | { [k: string]: Json };

// JSON text in which Num values are written as raw numbers, exactly as their text
export function toJsonText(v: Json): string {
  if (v instanceof Num) return v.text;
  if (v === null || v === undefined) return 'null';
  if (Array.isArray(v)) return `[${v.map(toJsonText).join(',')}]`;
  if (typeof v === 'object') return `{${Object.entries(v).filter(([, x]) => x !== undefined).map(([k, x]) => `${JSON.stringify(k)}:${toJsonText(x)}`).join(',')}}`;
  return JSON.stringify(v);
}

// Parses JSON keeping every number's text (used to check ETA's samples)
export function parseKeepNumbers(text: string): Json {
  let i = 0;
  const ws = () => { while (/\s/.test(text[i])) i++; };
  const value = (): Json => {
    ws();
    const c = text[i];
    if (c === '{') {
      i++; const o: Record<string, Json> = {}; ws();
      if (text[i] === '}') { i++; return o; }
      for (;;) { ws(); const k = value() as string; ws(); i++; o[k] = value(); ws(); if (text[i++] === '}') return o; }
    }
    if (c === '[') {
      i++; const a: Json[] = []; ws();
      if (text[i] === ']') { i++; return a; }
      for (;;) { a.push(value()); ws(); if (text[i++] === ']') return a; }
    }
    if (c === '"') {
      let j = i + 1;
      while (text[j] !== '"') j += text[j] === '\\' ? 2 : 1;
      const s = JSON.parse(text.slice(i, j + 1)); i = j + 1; return s;
    }
    const m = /^(-?\d+(\.\d+)?([eE][+-]?\d+)?|true|false|null)/.exec(text.slice(i));
    if (!m) throw new Error(`Bad JSON at ${i}`);
    i += m[0].length;
    if (m[0] === 'true') return true;
    if (m[0] === 'false') return false;
    if (m[0] === 'null') return null;
    return new Num(m[0]);
  };
  return value();
}

// ETA's canonical serialisation: property names upper-cased and quoted, simple values quoted as
// written, objects recursed, an array's name written once and then again before each element.
// The signatures property is left out.
export function serialize(v: Json, top = true): string {
  if (v instanceof Num) return `"${v.text}"`;
  if (v === null || v === undefined) return '""';
  if (typeof v !== 'object') return `"${String(v)}"`;
  if (Array.isArray(v)) return v.map((x) => serialize(x, false)).join('');
  let out = '';
  for (const [k, x] of Object.entries(v)) {
    if (x === undefined) continue;
    if (top && k.toLowerCase() === 'signatures') continue;
    const name = `"${k.toUpperCase()}"`;
    if (Array.isArray(x)) out += name + x.map((e) => name + serialize(e, false)).join('');
    else out += name + serialize(x, false);
  }
  return out;
}

export const sha256Hex = (s: string) => createHash('sha256').update(Buffer.from(s, 'utf8')).digest('hex');

// ---------- building the document

export class EtaBuildError extends Error { name = 'BuildError'; }

export type EtaSettings = {
  rin: string; name: string; branch_id: string; activity_code: string;
  governate: string; region_city: string; street: string; building_number: string; postal_code?: string;
  version?: '1.0' | '0.9';
  signer?: 'server' | 'external' | 'manual';
  signer_url?: string; certificate?: string;
};

export type EtaCanonical = {
  number: string; issue_date: string; currency: string; exchange_rate?: number | null; created_at?: string;
  buyer?: { name?: string | null; vat?: string | null; other_id?: string | null; street?: string | null; city?: string | null; postal_code?: string | null; country?: string | null } | null;
  customer_tax_number?: string | null; customer_address?: string | null;
  lines: { description: string; quantity: number; unit_price: number; tax_category: string | null; tax_rate: number | null }[];
  line_codes: Record<string, any>[];
};

export const RIN = /^\d{9}$/;

// T1 (VAT) subtype for a line: the item's own setting wins
export function vatSubtype(category: string | null, rate: number, override?: string): string {
  if (override && /^V0(0[1-9]|10)$/.test(override)) return override;
  if (rate > 0) return 'V009';                         // general item sales
  if (category === 'E') return 'V003';                 // exempt
  if (category === 'O') return 'V004';                 // not subject to tax
  if (category === 'Z') return 'V001';                 // export (zero rate)
  return 'V004';
}

function receiverOf(c: EtaCanonical, issuerRin: string) {
  const b = c.buyer || {};
  const country = String(b.country || 'EG').toUpperCase();
  const taxId = String(c.customer_tax_number || b.vat || b.other_id || '').replace(/[\s-]/g, '');
  const name = (b.name || '').trim();
  let type: 'B' | 'P' | 'F';
  if (country !== 'EG') type = 'F';
  else if (RIN.test(taxId)) type = 'B';
  else type = 'P';
  if (type === 'B' && taxId === issuerRin) throw new EtaBuildError('The customer has the same tax registration number as your company.');
  if (type === 'P' && taxId && !/^\d{14}$/.test(taxId)) throw new EtaBuildError(`The customer’s tax number “${taxId}” isn’t a 9-digit Egyptian tax registration number or a 14-digit national ID. Fix it on the customer.`);
  const street = (b.street || c.customer_address || '').trim();
  const city = (b.city || '').trim();
  const address = type === 'P' && !street && !city ? undefined : {
    country, governate: city || '-', regionCity: city || '-', street: street || '-', buildingNumber: '0',
    ...(b.postal_code ? { postalCode: b.postal_code } : {})
  };
  if (type === 'B' && !name) throw new EtaBuildError('A business customer needs a name.');
  return { ...(address ? { address } : {}), type, ...(taxId ? { id: taxId } : {}), ...(name ? { name } : {}) };
}

// Issue time in UTC, never in the future
function issuedAt(c: EtaCanonical, now: Date): string {
  const today = now.toISOString().slice(0, 10);
  let d = now;
  if (c.issue_date && c.issue_date < today) d = new Date(`${c.issue_date}T10:00:00Z`);
  return d.toISOString().replace(/\.\d{3}Z$/, 'Z');
}

export function buildDocument(c: EtaCanonical, s: EtaSettings, env: EtaEnv, now = new Date()) {
  if (!RIN.test(String(s.rin || ''))) throw new EtaBuildError('Enter the company’s 9-digit tax registration number (RIN) in the ETA settings.');
  for (const [k, label] of [['name', 'company name'], ['activity_code', 'activity code'], ['governate', 'governorate'], ['region_city', 'city / region'], ['street', 'street'], ['building_number', 'building number']] as const) {
    if (!String(s[k] || '').trim()) throw new EtaBuildError(`Enter the ${label} in the ETA settings.`);
  }
  if (!c.lines.length) throw new EtaBuildError('This invoice has no lines.');
  const version = env === 'sandbox' && s.version === '0.9' ? '0.9' : '1.0';
  const currency = (c.currency || 'EGP').toUpperCase();
  const rate = currency === 'EGP' ? 1 : Number(c.exchange_rate || 0);
  if (currency !== 'EGP' && !(rate > 0)) throw new EtaBuildError(`This invoice is in ${currency} with no exchange rate to EGP. Add the rate on the invoice.`);

  const taxTotals = new Map<string, number>();
  let totalSales = 0, netAmount = 0, totalAmount = 0;
  const invoiceLines = c.lines.map((l, i) => {
    const codes = c.line_codes[i] || {};
    const itemType = String(codes.item_type || 'EGS').toUpperCase();
    const itemCode = String(codes.item_code || '').trim();
    if (!['EGS', 'GS1'].includes(itemType)) throw new EtaBuildError(`Line ${i + 1}: the item type must be EGS or GS1.`);
    if (!itemCode) throw new EtaBuildError(`Line ${i + 1} (“${l.description}”) has no ETA item code. Add its EGS or GS1 code under Item codes, or set a default.`);
    if (itemType === 'EGS' && !/^EG-\d{9}-.+/.test(itemCode)) throw new EtaBuildError(`The EGS code ${itemCode} should look like EG-${s.rin}-yourcode.`);
    const qty = round(Number(l.quantity) || 1, 5);
    if (!(qty > 0)) throw new EtaBuildError(`Line ${i + 1}: the quantity must be more than zero.`);
    const vatRate = round(Number(l.tax_rate || 0), 2);
    if (vatRate > 0 && ![14, 5, 10].includes(vatRate) && !codes.tax_subtype) throw new EtaBuildError(`Line ${i + 1} has ${vatRate}% tax. Egyptian VAT is 14% (or a special rate set on the item code).`);
    const amountSold = round(Number(l.unit_price) || 0, 5);
    const amountEGP = round(amountSold * rate, 5);
    const salesTotal = round(qty * amountEGP, 5);
    const netTotal = salesTotal;                                  // no line discount
    const t1 = round(netTotal * vatRate / 100, 5);
    const total = round(netTotal + t1, 5);
    totalSales += salesTotal; netAmount += netTotal; totalAmount += total;
    taxTotals.set('T1', (taxTotals.get('T1') || 0) + t1);
    return {
      description: (l.description || 'Item').slice(0, 500),
      itemType, itemCode,
      unitType: String(codes.unit_type || 'EA'),
      quantity: num(qty),
      internalCode: String(codes.internal_code || codes.item_key || i + 1).slice(0, 50),
      salesTotal: num(salesTotal),
      total: num(total),
      valueDifference: num(0),
      totalTaxableFees: num(0),
      netTotal: num(netTotal),
      itemsDiscount: num(0),
      unitValue: currency === 'EGP'
        ? { currencySold: 'EGP', amountEGP: num(amountEGP) }
        : { currencySold: currency, amountEGP: num(amountEGP), amountSold: num(amountSold), currencyExchangeRate: num(rate) },
      discount: { rate: num(0, 2), amount: num(0) },
      taxableItems: [{ taxType: 'T1', amount: num(t1), subType: vatSubtype(l.tax_category, vatRate, codes.tax_subtype), rate: num(vatRate, 2) }]
    };
  });

  const doc = {
    issuer: {
      address: {
        branchID: String(s.branch_id || '0'), country: 'EG', governate: s.governate.trim(), regionCity: s.region_city.trim(),
        street: s.street.trim(), buildingNumber: s.building_number.trim(), ...(s.postal_code ? { postalCode: s.postal_code.trim() } : {})
      },
      type: 'B', id: s.rin, name: s.name.trim()
    },
    receiver: receiverOf(c, s.rin),
    documentType: 'I',
    documentTypeVersion: version,
    dateTimeIssued: issuedAt(c, now),
    taxpayerActivityCode: String(s.activity_code).trim(),
    internalID: String(c.number).slice(0, 50),
    invoiceLines,
    totalDiscountAmount: num(0),
    totalSalesAmount: num(totalSales),
    netAmount: num(netAmount),
    taxTotals: Array.from(taxTotals).map(([taxType, amount]) => ({ taxType, amount: num(amount) })),
    totalAmount: num(totalAmount),
    extraDiscountAmount: num(0),
    totalItemsDiscountAmount: num(0)
  };
  const serialized = serialize(doc as unknown as Json);
  return { doc, serialized, sha256: sha256Hex(serialized), version };
}

// Adds the issuer signature and returns the JSON text to submit
export const withSignature = (doc: Record<string, any>, signature: string) =>
  toJsonText({ ...doc, signatures: [{ signatureType: 'I', value: signature }] } as unknown as Json);

// ---------- API

export type EtaResponse = { ok: boolean; status: number; body: any; network?: string; retryAfter?: number };

async function call(url: string, init: RequestInit): Promise<EtaResponse> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 25000);
  try {
    const res = await fetch(url, { ...init, signal: controller.signal });
    const text = await res.text();
    let body: any = null;
    try { body = text ? JSON.parse(text) : null; } catch { body = { text: text.slice(0, 2000) }; }
    return { ok: res.ok, status: res.status, body, retryAfter: Number(res.headers.get('retry-after')) || undefined };
  } catch (err: any) {
    return { ok: false, status: 0, body: null, network: err?.name === 'AbortError' ? 'The ETA took too long to answer' : String(err?.message || err) };
  } finally {
    clearTimeout(timer);
  }
}

// Tokens last an hour; ETA asks integrators not to fetch a new one for every call
const tokens = new Map<string, { token: string; until: number }>();

export async function token(env: EtaEnv, clientId: string, clientSecret: string, fresh = false): Promise<{ token?: string; error?: string; status: number }> {
  const key = `${env}:${clientId}:${sha256Hex(clientSecret)}`;
  const hit = tokens.get(key);
  if (!fresh && hit && hit.until > Date.now()) return { token: hit.token, status: 200 };
  const r = await call(`${ETA_HOSTS[env].id}/connect/token`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded', Accept: 'application/json' },
    body: new URLSearchParams({ grant_type: 'client_credentials', client_id: clientId, client_secret: clientSecret, scope: 'InvoicingAPI' }).toString()
  });
  if (r.ok && r.body?.access_token) {
    tokens.set(key, { token: r.body.access_token, until: Date.now() + (Number(r.body.expires_in || 3600) - 120) * 1000 });
    return { token: r.body.access_token, status: r.status };
  }
  const code = r.body?.error;
  const error = r.network ? `The ETA couldn’t be reached: ${r.network}`
    : code === 'invalid_scope' ? 'This ERP registration isn’t allowed to use the invoicing API.'
    // Pre-production answers a wrong client with a bare 400 { supportID } (checked Nov 2026)
    : code === 'invalid_client' || ((r.status === 400 || r.status === 401) && !code)
      ? `The ETA didn’t accept the client ID and secret. Check them in the ETA portal (ERP registration) for this environment.${r.body?.supportID ? ` ETA support ID ${r.body.supportID}.` : ''}`
    : `The ETA refused to sign in (${code || `HTTP ${r.status}`})`;
  return { error, status: r.status };
}

const authed = (t: string) => ({ Authorization: `Bearer ${t}`, Accept: 'application/json', 'Accept-Language': 'en' });

export const submitDocuments = (env: EtaEnv, t: string, docJsonTexts: string[]) =>
  call(`${ETA_HOSTS[env].api}/api/v1.0/documentsubmissions`, {
    method: 'POST', headers: { ...authed(t), 'Content-Type': 'application/json' }, body: `{"documents":[${docJsonTexts.join(',')}]}`
  });

export const getDocumentDetails = (env: EtaEnv, t: string, uuid: string) =>
  call(`${ETA_HOSTS[env].api}/api/v1.0/documents/${encodeURIComponent(uuid)}/details`, { method: 'GET', headers: authed(t) });

export const getSubmission = (env: EtaEnv, t: string, submissionUuid: string) =>
  call(`${ETA_HOSTS[env].api}/api/v1.0/documentsubmissions/${encodeURIComponent(submissionUuid)}?PageSize=10`, { method: 'GET', headers: authed(t) });

// The public link a QR code points at. ETA documents it as {baseUrl}/{uuid}/share/{longId} and
// returns it as publicUrl from Search Documents; the portal base below is the one the portal uses.
export const shareUrl = (env: EtaEnv, uuid: string, longId: string) => `${ETA_HOSTS[env].portal}/documents/${uuid}/share/${longId}`;

// Plain-English reading of ETA errors
export function readErrors(body: any): { code: string; plain: string; target?: string }[] {
  const out: { code: string; plain: string; target?: string }[] = [];
  const walk = (e: any, depth = 0) => {
    if (!e || depth > 4) return;
    const details = Array.isArray(e.details) ? e.details : [];
    if (e.message && (!details.length || depth > 0)) out.push({ code: String(e.code || e.error || 'ETA'), plain: String(e.message), target: e.propertyPath || e.target || undefined });
    details.forEach((d: any) => walk(d, depth + 1));
  };
  if (body?.rejectedDocuments?.length) body.rejectedDocuments.forEach((d: any) => walk(d.error));
  else if (body?.error && typeof body.error === 'object') walk(body.error);
  else if (body?.validationResults?.validationSteps) {
    for (const st of body.validationResults.validationSteps) if (st.status === 'Invalid' && st.error) walk(st.error);
  } else if (body?.error) out.push({ code: String(body.error), plain: String(body.error_description || body.error) });
  return out.map((e) => ({ ...e, plain: PLAIN[e.code] ? `${PLAIN[e.code]} (${e.plain})` : e.plain }));
}

const PLAIN: Record<string, string> = {
  BadStructure: 'The ETA couldn’t read the document structure.',
  MaximumSizeExceeded: 'The submission is too big for the ETA.',
  IncorrectSubmitter: 'These ETA credentials belong to a different taxpayer than the issuer on the invoice.',
  Forbidden: 'The ETA has blocked ERP submissions for this taxpayer profile.',
  DuplicateSubmission: 'The ETA received this exact submission in the last 10 minutes. Wait and check its status instead of sending again.'
};
