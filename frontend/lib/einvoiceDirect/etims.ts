// Kenya KRA eTIMS, OSCU (Online Sales Control Unit) system-to-system integration.
// Source: KRA "OSCU Specification Document v2.0" (April 2023),
//   https://www.kra.go.ke/images/publications/OSCU_Specification_Document_v2.0.pdf
// and the OSCU/VSCU sign-up guide v1.1. Checked against the live sandbox (Nov 2026):
//   - the /etims-api path is required (the sign-up guide's URL without it returns 404)
//   - there is no OAuth layer: every call after initialisation carries the headers tin, bhfId and
//     cmcKey (the "communication key" returned once by selectInitOsdcInfo)
//   - re-initialising an installed device returns 902, so the cmcKey must be stored the first time
// Prices sent to eTIMS are tax-inclusive: taxblAmt = totAmt and taxAmt = taxblAmt x rate / (100 + rate).
// Server only.

export type EtimsEnv = 'sandbox' | 'production';

export const ETIMS_BASE: Record<EtimsEnv, string> = {
  sandbox: 'https://etims-api-sbx.kra.go.ke/etims-api',
  production: 'https://etims-api.kra.go.ke/etims-api'
};

// The receipt verification page the QR code points at (route checked live on both hosts)
export const ETIMS_VERIFY: Record<EtimsEnv, string> = {
  sandbox: 'https://etims-sbx.kra.go.ke/common/link/etims/receipt/indexEtimsReceiptData?Data=',
  production: 'https://etims.kra.go.ke/common/link/etims/receipt/indexEtimsReceiptData?Data='
};

// Tax types (code class 04, spec section 4.1)
export const TAX_TYPES: Record<string, { label: string; rate: number }> = {
  A: { label: 'Exempt', rate: 0 },
  B: { label: 'Standard rate 16%', rate: 16 },
  C: { label: 'Zero-rated', rate: 0 },
  D: { label: 'Non-VAT', rate: 0 },
  E: { label: 'Reduced rate 8%', rate: 8 }
};

// Result codes (spec section 4.18), in plain English
export const RESULT_CODES: Record<string, string> = {
  '000': 'Accepted by KRA.',
  '001': 'KRA found nothing to return.',
  '900': 'KRA didn’t receive the PIN, branch and communication key with the request. Initialise the device again.',
  '901': 'KRA doesn’t recognise this device. Check the KRA PIN, branch ID and device serial number match the approved OSCU service request.',
  '902': 'This device is already installed with KRA. If the communication key was lost, ask KRA (timsupport@kra.go.ke) to reset the device.',
  '903': 'Only an OSCU device can be checked this way.',
  '910': 'KRA says a field in the request is missing or wrong.',
  '911': 'KRA received an empty request.',
  '912': 'KRA refused the request method.',
  '921': 'KRA already has this sale declared and won’t accept it again.',
  '922': 'KRA needs the sale before its invoice details.',
  '990': 'Too many lookups. Wait a little and try again.',
  '991': 'KRA had an error saving this. Try again.',
  '992': 'KRA had an error updating this. Try again.',
  '993': 'KRA had an error deleting this.',
  '994': 'KRA already has this (duplicate).',
  '995': 'KRA has no file to download.',
  '999': 'KRA had an unknown error. Try again later, or contact KRA support.'
};

export const plainResult = (code: string, msg?: string) =>
  RESULT_CODES[code] ? `${RESULT_CODES[code]}${code !== '000' && msg ? ` (KRA: ${msg})` : ''}` : `KRA answered ${code}${msg ? `: ${msg}` : ''}`;

export type EtimsResponse = { ok: boolean; http: number; resultCd: string; resultMsg: string; data: any; raw: any; network?: string };

// Keys in KRA's answers sometimes carry stray spaces ("curRcptNo "), so they are trimmed
const trimKeys = (v: any): any => {
  if (Array.isArray(v)) return v.map(trimKeys);
  if (v && typeof v === 'object') return Object.fromEntries(Object.entries(v).map(([k, x]) => [k.trim(), trimKeys(x)]));
  return v;
};

export async function etimsCall(env: EtimsEnv, path: string, body: Record<string, unknown>,
  headers?: { tin: string; bhfId: string; cmcKey: string }): Promise<EtimsResponse> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 25000);
  try {
    const res = await fetch(`${ETIMS_BASE[env]}/${path}`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Accept: 'application/json', ...(headers || {}) },
      body: JSON.stringify(body),
      signal: controller.signal
    });
    const text = await res.text();
    let raw: any = null;
    try { raw = trimKeys(JSON.parse(text)); } catch { raw = { text: text.slice(0, 2000) }; }
    const resultCd = String(raw?.resultCd ?? '');
    return { ok: res.ok && resultCd === '000', http: res.status, resultCd, resultMsg: String(raw?.resultMsg ?? ''), data: raw?.data ?? null, raw };
  } catch (err: any) {
    return { ok: false, http: 0, resultCd: '', resultMsg: '', data: null, raw: null, network: err?.name === 'AbortError' ? 'KRA took too long to answer' : String(err?.message || err) };
  } finally {
    clearTimeout(timer);
  }
}

export const initDevice = (env: EtimsEnv, tin: string, bhfId: string, dvcSrlNo: string) =>
  etimsCall(env, 'selectInitOsdcInfo', { tin, bhfId, dvcSrlNo });

// ---------- dates

const pad = (n: number) => String(n).padStart(2, '0');
// eTIMS dates are Kenya time (EAT, UTC+3, no daylight saving)
export function eat(d: Date) {
  const k = new Date(d.getTime() + 3 * 3600 * 1000);
  const date = `${k.getUTCFullYear()}${pad(k.getUTCMonth() + 1)}${pad(k.getUTCDate())}`;
  return { date, stamp: `${date}${pad(k.getUTCHours())}${pad(k.getUTCMinutes())}${pad(k.getUTCSeconds())}` };
}

// ---------- building the sale

export class EtimsBuildError extends Error { name = 'BuildError'; }

const r2 = (n: number) => Math.round((n + Number.EPSILON) * 100) / 100;

export type Canonical = {
  number: string; issue_date: string; currency: string;
  buyer?: { name?: string | null; vat?: string | null } | null;
  customer_tax_number?: string | null; customer_phone?: string | null;
  lines: { description: string; quantity: number; unit_price: number; net_amount: number; tax_category: string | null; tax_rate: number | null }[];
  line_codes: Record<string, any>[];
};

export type EtimsSettings = {
  tin: string; bhf_id: string; device_serial: string; payment_type?: string; user_name?: string; trade_name?: string;
};

// Picks the eTIMS tax type for one line: the item's own code wins, else from the rate and category
export function taxTypeFor(category: string | null, rate: number | null, override?: string): string {
  if (override && TAX_TYPES[override]) return override;
  const r = Number(rate || 0);
  if (r >= 15.5) return 'B';
  if (r > 0 && Math.abs(r - 8) < 0.01) return 'E';
  if (category === 'Z') return 'C';
  if (category === 'E') return 'A';
  if (category === 'O') return 'D';
  if (r > 0) throw new EtimsBuildError(`A line has ${r}% tax, which isn’t a Kenyan VAT rate (16% or 8%). Fix the tax rate on the invoice.`);
  return 'C';
}

// KRA PIN: a letter, 9 digits, a letter (e.g. P051234567X)
export const PIN = /^[AP]\d{9}[A-Z]$/;

export function buildSale(c: Canonical, s: EtimsSettings, invcNo: number, now: Date) {
  if (!PIN.test(s.tin)) throw new EtimsBuildError('The company’s KRA PIN doesn’t look right (it should be like P051234567X).');
  if ((c.currency || 'KES').toUpperCase() !== 'KES') throw new EtimsBuildError(`eTIMS only takes invoices in Kenyan shillings (KES). This one is in ${c.currency}.`);
  if (!c.lines.length) throw new EtimsBuildError('This invoice has no lines.');
  const when = eat(now);
  const issued = (c.issue_date || '').replace(/-/g, '');
  const buyerPin = (c.customer_tax_number || c.buyer?.vat || '').trim().toUpperCase();
  const totals: Record<string, { taxbl: number; tax: number }> = { A: { taxbl: 0, tax: 0 }, B: { taxbl: 0, tax: 0 }, C: { taxbl: 0, tax: 0 }, D: { taxbl: 0, tax: 0 }, E: { taxbl: 0, tax: 0 } };
  const user = (s.user_name || 'Get-ly').slice(0, 20);

  const itemList = c.lines.map((l, i) => {
    const codes = c.line_codes[i] || {};
    const itemCd = String(codes.item_code || '').trim();
    const itemClsCd = String(codes.item_class_code || '').trim();
    if (!itemCd) throw new EtimsBuildError(`Line ${i + 1} (“${l.description}”) has no eTIMS item code. Add one under Item codes, or set a default.`);
    if (!/^[A-Z]{2}[123][A-Z0-9]{1,2}[A-Z0-9]{1,2}\d{7}$/.test(itemCd)) throw new EtimsBuildError(`The eTIMS item code ${itemCd} isn’t in KRA’s format (like KE2NTU0000001: country, product type, packaging unit, quantity unit, 7-digit number).`);
    if (!/^\d{10}$/.test(itemClsCd)) throw new EtimsBuildError(`Line ${i + 1} needs a 10-digit KRA item classification code.`);
    const ty = taxTypeFor(l.tax_category, l.tax_rate, codes.tax_type);
    const rate = TAX_TYPES[ty].rate;
    const qty = Number(l.quantity) || 1;
    const prc = r2(Number(l.unit_price) * (1 + rate / 100));           // tax-inclusive unit price
    const splyAmt = r2(prc * qty);
    const taxAmt = r2(splyAmt * rate / (100 + rate));
    totals[ty].taxbl = r2(totals[ty].taxbl + splyAmt);
    totals[ty].tax = r2(totals[ty].tax + taxAmt);
    return {
      itemSeq: i + 1, itemCd, itemClsCd, itemNm: (l.description || 'Item').slice(0, 200), bcd: null,
      pkgUnitCd: codes.pkg_unit || 'NT', pkg: qty, qtyUnitCd: codes.qty_unit || 'U', qty,
      prc, splyAmt, dcRt: 0, dcAmt: 0, isrccCd: null, isrccNm: null, isrcRt: null, isrcAmt: null,
      taxTyCd: ty, taxblAmt: splyAmt, taxAmt, totAmt: splyAmt
    };
  });
  const totTaxblAmt = r2(Object.values(totals).reduce((a, t) => a + t.taxbl, 0));
  const totTaxAmt = r2(Object.values(totals).reduce((a, t) => a + t.tax, 0));

  return {
    tin: s.tin, bhfId: s.bhf_id,
    trdInvcNo: String(c.number).slice(0, 50), invcNo, orgInvcNo: 0,
    custTin: PIN.test(buyerPin) ? buyerPin : null, custNm: (c.buyer?.name || '').slice(0, 60) || null,
    salesTyCd: 'N', rcptTyCd: 'S', pmtTyCd: s.payment_type || '02', salesSttsCd: '02',
    cfmDt: when.stamp, salesDt: /^\d{8}$/.test(issued) ? issued : when.date, stockRlsDt: when.stamp,
    cnclReqDt: null, cnclDt: null, rfdDt: null, rfdRsnCd: null,
    totItemCnt: itemList.length,
    taxblAmtA: totals.A.taxbl, taxblAmtB: totals.B.taxbl, taxblAmtC: totals.C.taxbl, taxblAmtD: totals.D.taxbl, taxblAmtE: totals.E.taxbl,
    taxRtA: 0, taxRtB: 16, taxRtC: 0, taxRtD: 0, taxRtE: 8,
    taxAmtA: totals.A.tax, taxAmtB: totals.B.tax, taxAmtC: totals.C.tax, taxAmtD: totals.D.tax, taxAmtE: totals.E.tax,
    totTaxblAmt, totTaxAmt, totAmt: totTaxblAmt,
    prchrAcptcYn: 'N', remark: null, regrId: user, regrNm: user, modrId: user, modrNm: user,
    receipt: {
      custTin: PIN.test(buyerPin) ? buyerPin : null, custMblNo: (c.customer_phone || '').slice(0, 20) || null,
      rcptPbctDt: when.stamp, trdeNm: (s.trade_name || '').slice(0, 20) || null, adrs: null, topMsg: null, btmMsg: null, prchrAcptcYn: 'N'
    },
    itemList
  };
}

// The item registration (saveItem) for one line's codes, so KRA knows the item before the sale
export function itemRegistration(s: EtimsSettings, codes: Record<string, any>, name: string, price: number) {
  const user = (s.user_name || 'Get-ly').slice(0, 20);
  const itemCd = String(codes.item_code);
  return {
    tin: s.tin, bhfId: s.bhf_id, itemCd, itemClsCd: String(codes.item_class_code), itemTyCd: itemCd.charAt(2),
    itemNm: (codes.item_name || name || 'Item').slice(0, 200), itemStdNm: null, orgnNatCd: itemCd.slice(0, 2),
    pkgUnitCd: codes.pkg_unit || 'NT', qtyUnitCd: codes.qty_unit || 'U', taxTyCd: codes.tax_type || 'B',
    btchNo: null, bcd: null, dftPrc: r2(price), grpPrcL1: null, grpPrcL2: null, grpPrcL3: null, grpPrcL4: null, grpPrcL5: null,
    addInfo: null, sftyQty: null, isrcAplcbYn: 'N', useYn: 'Y', regrId: user, regrNm: user, modrId: user, modrNm: user
  };
}

// The QR text: KRA's verification page with PIN + branch + receipt signature
export const receiptQr = (env: EtimsEnv, tin: string, bhfId: string, rcptSign: string) => `${ETIMS_VERIFY[env]}${tin}${bhfId}${rcptSign}`;

// Printed form of internal data and signature: a dash after every 4 characters (TIS spec 6.23)
export const dashed = (s: string) => (s || '').replace(/(.{4})(?=.)/g, '$1-');
