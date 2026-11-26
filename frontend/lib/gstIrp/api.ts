import { assertPublic } from '../publicAddress';
import { authBody, decryptData, decryptSek, encryptPayload, newAppKey } from './crypto';

// Calls to the GST e-invoice system (the NIC Invoice Registration Portal, IRP) for direct API
// access: sign in, generate and cancel an IRN, look one up by document details, and generate an
// e-way bill from an IRN. Every call carries the company's API client id and secret (from the IRP's
// API registration) and its GSTIN; calls after sign-in also carry the API user name and auth token,
// and their payloads are AES-encrypted with the session key (SEK). Server only.

export type Env = 'sandbox' | 'production';
export type Irp = 'nic1' | 'nic2';

// Sandbox hosts from the IRP sandbox portal's endpoint list. Production hosts are given on the
// production API portal only after IP whitelisting, so the company saves its production URL (settings).
export const SANDBOX_URLS: Record<Irp, string> = {
  nic1: 'https://einv1api.gstsandbox.nic.in',
  nic2: 'https://einv2api.gstsandbox.nic.in'
};
export function baseUrl(env: Env, irp: Irp, productionUrl?: string | null): string {
  if (env === 'sandbox') return SANDBOX_URLS[irp];
  const u = String(productionUrl || '').trim().replace(/\/+$/, '');
  if (!/^https:\/\/[a-z0-9.-]+(:[0-9]+)?$/i.test(u)) throw new Error('Add the production API URL the IRP gave you (after IP whitelisting) on the GST e-invoice page.');
  return u;
}

export const PATHS = {
  auth: '/eivital/v1.04/auth',
  generate: '/eicore/v1.03/Invoice',
  cancel: '/eicore/v1.03/Invoice/Cancel',
  byIrn: (irn: string) => `/eicore/v1.03/Invoice/irn/${encodeURIComponent(irn)}`,
  byDoc: (type: string, no: string, date: string) =>
    `/eicore/v1.03/Invoice/irnbydocdetails?doctype=${encodeURIComponent(type)}&docnum=${encodeURIComponent(no)}&docdate=${encodeURIComponent(date)}`,
  ewb: '/eiewb/v1.03/ewaybill',
  gstin: (g: string) => `/eivital/v1.04/Master/gstin/${encodeURIComponent(g)}`
};

export type Credentials = { client_id: string; client_secret: string; api_user: string; api_password: string; gstin: string; public_key: string; production_url?: string | null };
export type Session = { token: string; sek: string; expires_at: string };   // sek as base64 (already decrypted)
export type IrpError = { code: string; plain: string; message?: string };
export type Answer<T = any> = { ok: boolean; httpStatus: number; data: T | null; errors: IrpError[]; info: any; network?: string; raw?: any };

type Fetch = typeof fetch;
let fetcher: Fetch = (input, init) => fetch(input, init);
export const setFetch = (f: Fetch | null) => { fetcher = f || ((input, init) => fetch(input, init)); };

// Plain English for the IRP error codes people meet most often
const PLAIN: Record<string, string> = {
  '1005': 'The IRP sign-in has expired. It will sign in again and retry.',
  '2150': 'This invoice already has an IRN.',
  '2163': 'The document date can’t be in the future.',
  '2169': 'The buyer GSTIN isn’t active with GST.',
  '2172': 'The total doesn’t add up. Check the line amounts and GST.',
  '2176': 'The HSN code isn’t valid.',
  '2182': 'The GSTIN is cancelled or not active.',
  '2189': 'The item value doesn’t add up (quantity × price, discount and tax).',
  '2230': 'The IRN can’t be cancelled: more than 24 hours have passed since it was generated. Issue a credit note instead.',
  '2270': 'The IRN can’t be cancelled after an e-way bill was made from it. Cancel the e-way bill first.',
  '2278': 'This IRN was already cancelled.',
  '2283': 'This IRN is no longer available on the IRP (it is older than allowed for this lookup).',
  '3028': 'The GSTIN isn’t registered with GST.',
  '3029': 'The GSTIN isn’t active.',
  '2283A': 'The invoice is older than the time allowed for reporting to the IRP.',
  '4002': 'The distance for the e-way bill is outside what is allowed for these PIN codes.',
  '4019': 'Give a transport document number or a vehicle number for the e-way bill.'
};
export const plainFor = (code: string, message?: string) => PLAIN[code] || (message ? `The IRP said: ${message}` : `The IRP refused this (code ${code}).`);

function readErrors(body: any): IrpError[] {
  const raw = body?.ErrorDetails || body?.errorDetails || body?.error || [];
  const list = Array.isArray(raw) ? raw : [raw];
  return list.filter(Boolean).map((e: any) => {
    const code = String(e.ErrorCode ?? e.errorCodes ?? e.code ?? 'IRP');
    const message = String(e.ErrorMessage ?? e.message ?? '');
    return { code, message, plain: plainFor(code, message) };
  });
}

async function call(url: string | (() => string), init: RequestInit): Promise<{ status: number; body: any; network?: string }> {
  try {
    const target = typeof url === 'function' ? url() : url;
    // The production address is the company's own setting: public https hosts only, no redirects
    if (!Object.values(SANDBOX_URLS).some((s) => target.startsWith(s + '/'))) {
      try { await assertPublic(new URL(target)); } catch { return { status: 0, body: null, network: 'The production API URL must be a public https address' }; }
    }
    const res = await fetcher(target, { ...init, redirect: 'error', signal: AbortSignal.timeout(30000) });
    const text = await res.text();
    let body: any = text;
    try { body = JSON.parse(text); } catch { /* not JSON */ }
    return { status: res.status, body };
  } catch (err: any) {
    return { status: 0, body: null, network: err?.name === 'TimeoutError' ? 'The IRP didn’t answer in time' : 'The IRP couldn’t be reached' };
  }
}

// The API documents client_id/client_secret/Gstin; NIC's own samples send client-id/client-secret/gstin.
// Both are sent (header names are case-insensitive, so Gstin and gstin are one header).
const baseHeaders = (c: Credentials) => ({
  'Content-Type': 'application/json', Accept: 'application/json',
  client_id: c.client_id, client_secret: c.client_secret, 'client-id': c.client_id, 'client-secret': c.client_secret, Gstin: c.gstin
});

export async function authenticate(env: Env, irp: Irp, c: Credentials): Promise<Answer<Session>> {
  const appKey = newAppKey();
  const r = await call(baseUrl(env, irp, c.production_url) + PATHS.auth, {
    method: 'POST', headers: { ...baseHeaders(c), user_name: c.api_user },
    body: JSON.stringify(authBody(c.public_key, c.api_user, c.api_password, appKey))
  });
  if (r.network) return { ok: false, httpStatus: 0, data: null, errors: [{ code: 'NETWORK', plain: r.network }], info: null, network: r.network };
  const b = r.body;
  if (b && String(b.Status) === '1' && b.Data?.AuthToken && b.Data?.Sek) {
    const sek = decryptSek(appKey, b.Data.Sek);
    return { ok: true, httpStatus: r.status, errors: [], info: null,
      data: { token: String(b.Data.AuthToken), sek: sek.toString('base64'), expires_at: irpTime(b.Data.TokenExpiry) } };
  }
  const errors = readErrors(b);
  return { ok: false, httpStatus: r.status, data: null, info: null, raw: b,
    errors: errors.length ? errors.map((e) => ({ ...e, plain: `The IRP refused the sign-in: ${e.message || e.code}. Check the API user name, password, client id and client secret.` }))
      : [{ code: 'AUTH', plain: 'The IRP refused the sign-in. Check the API user name, password, client id and client secret.' }] };
}

// "2026-11-22 18:30:00" (India time) to ISO
export function irpTime(t: unknown): string {
  const m = /^(\d{4})-(\d{2})-(\d{2})[ T](\d{2}):(\d{2}):(\d{2})/.exec(String(t || ''));
  if (!m) return new Date(Date.now() + 5 * 3600_000).toISOString();
  return new Date(`${m[1]}-${m[2]}-${m[3]}T${m[4]}:${m[5]}:${m[6]}+05:30`).toISOString();
}

async function authed<T>(env: Env, irp: Irp, c: Credentials, s: Session, method: 'GET' | 'POST', path: string, payload?: unknown): Promise<Answer<T>> {
  const sek = Buffer.from(s.sek, 'base64');
  const r = await call(baseUrl(env, irp, c.production_url) + path, {
    method, headers: { ...baseHeaders(c), user_name: c.api_user, AuthToken: s.token },
    body: payload === undefined ? undefined : JSON.stringify(encryptPayload(sek, payload))
  });
  if (r.network) return { ok: false, httpStatus: 0, data: null, errors: [{ code: 'NETWORK', plain: r.network }], info: null, network: r.network };
  const b = r.body;
  const info = b?.InfoDtls ?? b?.Info ?? null;
  if (b && String(b.Status) === '1' && b.Data) {
    let data: any = b.Data;
    if (typeof data === 'string') {
      try { data = decryptData(sek, data); } catch { return { ok: false, httpStatus: r.status, data: null, info, errors: [{ code: 'DECRYPT', plain: 'The IRP’s answer couldn’t be read (session key mismatch). It will sign in again and retry.' }] }; }
    }
    return { ok: true, httpStatus: r.status, data, errors: [], info };
  }
  return { ok: false, httpStatus: r.status, data: null, info, raw: typeof b === 'object' ? b : { text: String(b || '') },
    errors: readErrors(b).length ? readErrors(b) : [{ code: String(r.status || 'IRP'), plain: `The IRP answered with an error (HTTP ${r.status}).` }] };
}

export type IrnResult = { AckNo: number | string; AckDt: string; Irn: string; SignedInvoice: string; SignedQRCode: string; Status?: string; EwbNo?: number | null; EwbDt?: string | null; EwbValidTill?: string | null; Remarks?: string | null };

export const generateIrn = (env: Env, irp: Irp, c: Credentials, s: Session, inv: unknown) => authed<IrnResult>(env, irp, c, s, 'POST', PATHS.generate, inv);
export const cancelIrn = (env: Env, irp: Irp, c: Credentials, s: Session, irn: string, reason: '1' | '2' | '3' | '4', remark: string) =>
  authed<{ Irn: string; CancelDate: string }>(env, irp, c, s, 'POST', PATHS.cancel, { Irn: irn, CnlRsn: reason, CnlRem: remark.slice(0, 100) || 'Cancelled' });
export const irnByDoc = (env: Env, irp: Irp, c: Credentials, s: Session, type: string, no: string, date: string) =>
  authed<IrnResult>(env, irp, c, s, 'GET', PATHS.byDoc(type, no, date));
export const irnDetails = (env: Env, irp: Irp, c: Credentials, s: Session, irn: string) => authed<IrnResult>(env, irp, c, s, 'GET', PATHS.byIrn(irn));
export const gstinDetails = (env: Env, irp: Irp, c: Credentials, s: Session, gstin: string) => authed<any>(env, irp, c, s, 'GET', PATHS.gstin(gstin));
export const ewbByIrn = (env: Env, irp: Irp, c: Credentials, s: Session, body: Record<string, unknown>) =>
  authed<{ EwbNo: number | string; EwbDt: string; EwbValidTill: string | null; Remarks?: string | null }>(env, irp, c, s, 'POST', PATHS.ewb, body);

// Errors that mean "sign in again and retry once"
export const sessionExpired = (a: Answer) => a.httpStatus === 401 || a.httpStatus === 403 || a.errors.some((e) => e.code === '1005' || e.code === 'DECRYPT');
// Worth trying again later (network, IRP down)
export const retryable = (a: Answer) => a.httpStatus === 0 || a.httpStatus >= 500 || a.httpStatus === 429;
