// FBR POS integration (Pakistan, Tier-1 retailers): reports a completed till sale to FBR's IMS
// POS API and reads back the FBR invoice number for the receipt. Field names follow PRAL's
// IMS POS PostData API. FBR publishes no field-level spec for it; the fields match the FBR IMS
// package and the integrations built on it. Receipt rules: Sales Tax Rules 150ZEB. Server only.

import type { Env } from './di';

export const POS_URLS: Record<Env, string> = {
  sandbox: 'https://esp.fbr.gov.pk:8244/FBR/v1/api/Live/PostData',
  production: 'https://gw.fbr.gov.pk/imsp/v1/api/Live/PostData'
};

// FBR's POS service fee per invoice (Rs 1), shown on the receipt
export const POS_FEE = 1;

export type PosSource = {
  id: string; number: number | string; created_at: string; paid_at: string | null; subtotal: number; discount: number; tax: number; total: number;
  points_value: number | null; payment_method: string | null; customer_name: string | null; phone: string | null;
  buyer: { tax_number: string | null; ntn_cnic: string | null; registration: string | null } | null;
  payments: string[];
  lines: { name: string; sku: string | null; item_id: string | null; quantity: number; unit_price: number; discount: number; tax_rate: number | null;
    net: number; tax: number; total: number; hs_code: string | null }[];
};

const r2 = (n: number) => Math.round((Number(n) || 0) * 100) / 100;
const digits = (v: string | null | undefined) => String(v || '').replace(/[^0-9]/g, '');

// PaymentMode: 1 cash, 2 card, 3 gift voucher, 4 loyalty card, 5 mixed, 6 cheque
export function paymentMode(methods: string[]): number {
  const kinds = new Set(methods.map((m) => {
    if (/cash/i.test(m)) return 1;
    if (/gift|voucher|store_credit/i.test(m)) return 3;
    if (/point|loyal/i.test(m)) return 4;
    if (/cheque|check/i.test(m)) return 6;
    return 2; // card, wallet, QR and bank transfers count as card / digital
  }));
  if (kinds.size === 0) return 1;
  if (kinds.size > 1) return 5;
  return Array.from(kinds)[0];
}

// Local time in Pakistan, "yyyy-MM-dd HH:mm:ss"
export function pkTime(iso: string) {
  const d = new Date(new Date(iso).getTime() + 5 * 3600 * 1000);
  return d.toISOString().replace('T', ' ').slice(0, 19);
}

export function buildPosInvoice(posId: string, src: PosSource, opts: { fee: boolean }) {
  const buyerId = digits(src.buyer?.ntn_cnic || src.buyer?.tax_number);
  const items = src.lines.map((l, i) => ({
    ItemCode: String(l.sku || l.item_id || `ITEM${i + 1}`).slice(0, 50),
    ItemName: String(l.name || 'Item').slice(0, 150),
    Quantity: Number(l.quantity) || 1,
    PCTCode: (l.hs_code || '').replace(/[^0-9]/g, '').padEnd(8, '0').slice(0, 8) || '00000000',
    TaxRate: Number(l.tax_rate || 0),
    SaleValue: r2(l.net),
    TotalAmount: r2(l.total),
    TaxCharged: r2(l.tax),
    Discount: r2(l.discount),
    FurtherTax: 0,
    InvoiceType: 1,
    RefUSIN: null
  }));
  const fee = opts.fee ? POS_FEE : 0;
  const saleValue = r2(items.reduce((a, b) => a + b.SaleValue, 0));
  const tax = r2(items.reduce((a, b) => a + b.TaxCharged, 0));
  return {
    InvoiceNumber: '',
    POSID: Number(posId),
    USIN: `S${src.number}`,
    DateTime: pkTime(src.paid_at || src.created_at),
    BuyerNTN: buyerId.length === 7 ? buyerId : '',
    BuyerCNIC: buyerId.length === 13 ? buyerId : '',
    BuyerName: src.customer_name || '',
    BuyerPhoneNumber: digits(src.phone).slice(0, 15),
    TotalBillAmount: r2(Number(src.total) - Number(src.points_value || 0) + fee),
    TotalQuantity: items.reduce((a, b) => a + b.Quantity, 0),
    TotalSaleValue: saleValue,
    TotalTaxCharged: tax,
    Discount: r2(src.discount),
    FurtherTax: 0,
    PaymentMode: paymentMode(src.payments),
    RefUSIN: null,
    InvoiceType: 1,
    POSFee: fee,
    Items: items
  };
}

export type PosAnswer = { ok: boolean; httpStatus: number; network?: string; invoiceNumber: string | null; errors: { code: string; message: string; plain: string }[]; body: any };

export function readPosAnswer(status: number, body: any, network?: string): PosAnswer {
  if (network) return { ok: false, httpStatus: 0, network, invoiceNumber: null, body: null, errors: [{ code: 'NETWORK', message: network, plain: 'FBR couldn’t be reached. The sale is kept and reported again by itself.' }] };
  if (status === 401 || status === 403) {
    return { ok: false, httpStatus: status, invoiceNumber: null, body, errors: [{ code: 'TOKEN', message: body?.fault?.message || `HTTP ${status}`, plain: status === 403 ? 'FBR blocked this request. Check that the POS token belongs to this POS ID and environment (test POS IDs come from e.fbr.gov.pk).' : 'FBR refused the POS token. Check the POS ID and token on the FBR page.' }] };
  }
  const code = String(body?.Code ?? body?.code ?? '');
  const number = body?.InvoiceNumber || body?.invoiceNumber || null;
  const ok = status >= 200 && status < 300 && code === '100' && !!number;
  const errors: PosAnswer['errors'] = [];
  if (!ok) {
    const msg = String(body?.Errors || body?.Response || body?.message || (typeof body === 'string' ? body.slice(0, 200) : `HTTP ${status}`));
    errors.push({ code: code || `HTTP${status}`, message: msg, plain: code === '101' ? 'FBR rejected this sale. ' + msg : msg || 'FBR rejected this sale.' });
  }
  return { ok, httpStatus: status, invoiceNumber: ok ? String(number) : null, errors, body };
}

export async function callPos(env: Env, token: string, payload: unknown): Promise<PosAnswer> {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), 20000);
  try {
    const res = await fetch(POS_URLS[env], {
      method: 'POST', signal: ctrl.signal,
      headers: { 'Content-Type': 'application/json', Accept: 'application/json', Authorization: `Bearer ${token}` },
      body: JSON.stringify(payload)
    });
    const text = await res.text();
    let body: any = text;
    try { body = JSON.parse(text); } catch { /* not JSON */ }
    return readPosAnswer(res.status, body);
  } catch (err: any) {
    return readPosAnswer(0, null, err?.name === 'AbortError' ? 'FBR took too long to answer' : String(err?.message || err));
  } finally {
    clearTimeout(timer);
  }
}

export const posRetryable = (a: PosAnswer) => !!a.network || a.httpStatus >= 500 || a.httpStatus === 429 || a.httpStatus === 401 || a.httpStatus === 403;
