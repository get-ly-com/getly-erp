// Server only: the mobile money live feed. Payments to a company's M-Pesa paybill or till arrive
// as Safaricom Daraja C2B callbacks; MTN MoMo collections are requests to pay whose result MoMo
// posts back. Both are recorded through the accounting.mm_srv_* database functions, which need the
// server key (EINVOICE_SERVER_KEY), so the browser never sees a company's keys.
//
// Sources (checked 2026-11-22; notes in the side-session notes, mobile-money-api-research.md):
//   Daraja: oauth/v1/generate, mpesa/c2b/v2/registerurl, mpesa/c2b/v2/simulate (sandbox only).
//     Callback URLs must not contain "M-Pesa", "Safaricom", "exe", "exec", "cmd", "SQL" or "query",
//     so ours live under /api/mobile-money/c2b/<token>/confirm|validate. Callbacks are unsigned and
//     Safaricom publishes no source IP list: the 64-hex per-connection token is the gate, plus an
//     optional allow-list (MOBILE_MONEY_CALLBACK_IPS) if one is ever published.
//   MoMo Open API: sandbox https://sandbox.momodeveloper.mtn.com, X-Target-Environment "sandbox",
//     currency EUR; production https://proxy.momoapi.mtn.com with the country environment
//     (mtnuganda, mtnghana, ...). Callbacks are unsigned and sent once, so we always ask MoMo for
//     the status ourselves before recording anything.
import type { SupabaseClient } from '@supabase/supabase-js';
import { randomUUID } from 'node:crypto';
import type { NextApiRequest } from 'next';
import { clientIp } from '@/lib/serverDb';
import { HttpError, serverKey } from '@/lib/zatca/server';

export async function mmSrv<T = any>(db: SupabaseClient, name: string, params: Record<string, unknown>): Promise<T> {
  const { data, error } = await db.schema('accounting').rpc(name, { p_key: serverKey(), ...params });
  if (error) {
    const status = error.code === '42501' ? 403 : error.code === 'P0001' ? 400 : error.code === 'PGRST301' ? 401 : 500;
    throw new HttpError(status, status === 500 ? 'Something went wrong talking to the database. Please try again.' : error.message);
  }
  return data as T;
}

const TOKEN = /^[0-9a-f]{64}$/;
export const validToken = (t: unknown): t is string => typeof t === 'string' && TOKEN.test(t);

// Source allow-list for callbacks ("1.2.3.0/24,5.6.7.8"; "*" switches the check off).
// M-Pesa C2B callbacks are unsigned, so by default only Safaricom's callback ranges may post them
// (196.201.212-214.0/24: widely documented by integrators, not published by Safaricom; override with
// MPESA_CALLBACK_IPS if Safaricom moves). MoMo callbacks re-ask MTN for the real status, so they stay open
// unless MOBILE_MONEY_CALLBACK_IPS is set. A refused callback loses no money: the payment still went
// through, it just isn't matched automatically (security review 2026-11-25).
const MPESA_DEFAULT = '196.201.212.0/24,196.201.213.0/24,196.201.214.0/24';
export function callerAllowed(req: NextApiRequest, provider: 'mpesa' | 'momo' = 'momo'): boolean {
  const raw = provider === 'mpesa'
    ? (process.env.MPESA_CALLBACK_IPS || process.env.MOBILE_MONEY_CALLBACK_IPS || MPESA_DEFAULT)
    : (process.env.MOBILE_MONEY_CALLBACK_IPS || '');
  if (raw.trim() === '*') return true;
  const list = raw.split(',').map((s) => s.trim()).filter(Boolean);
  if (!list.length) return true;
  const ip = clientIp(req).replace(/^::ffff:/, '');
  const toNum = (a: string) => a.split('.').reduce((n, p) => (n << 8) + (Number(p) & 255), 0) >>> 0;
  if (!/^\d+\.\d+\.\d+\.\d+$/.test(ip)) return false;
  return list.some((entry) => {
    const [base, bits] = entry.split('/');
    const mask = bits ? (~0 << (32 - Number(bits))) >>> 0 : 0xffffffff;
    return (toNum(ip) & mask) === (toNum(base) & mask);
  });
}

async function call(url: string, init: RequestInit & { timeout?: number } = {}) {
  let r: Response;
  try {
    r = await fetch(url, { ...init, redirect: 'error', signal: AbortSignal.timeout(init.timeout || 20000) });
  } catch (err: any) {
    return { ok: false, status: 0, json: null as any, text: `Could not reach the provider: ${err?.message || 'no answer'}` };
  }
  const text = await r.text();
  let json: any = null;
  try { json = text ? JSON.parse(text) : null; } catch { json = null; }
  return { ok: r.ok, status: r.status, json, text: text.slice(0, 500) };
}

const why = (who: string, r: { status: number; json: any; text: string }) =>
  `${who}: ${r.json?.errorMessage || r.json?.ResponseDescription || r.json?.message || r.json?.reason || r.text || `HTTP ${r.status}`}`.slice(0, 280);

// ---------------------------------------------------------------- Daraja (M-Pesa)

export type MpesaSecrets = { consumer_key?: string; consumer_secret?: string };
export const darajaBase = (mode: string) => (mode === 'live' ? 'https://api.safaricom.co.ke' : 'https://sandbox.safaricom.co.ke');

export async function darajaToken(mode: string, s: MpesaSecrets | null) {
  if (!s?.consumer_key || !s?.consumer_secret) throw new HttpError(400, 'Add the consumer key and secret from your Daraja app first');
  const r = await call(`${darajaBase(mode)}/oauth/v1/generate?grant_type=client_credentials`, {
    headers: { Authorization: `Basic ${Buffer.from(`${s.consumer_key}:${s.consumer_secret}`).toString('base64')}` }
  });
  if (!r.ok || !r.json?.access_token) throw new HttpError(400, r.status === 400 || r.status === 401 ? 'Safaricom did not accept the consumer key and secret' : why('Safaricom', r));
  return String(r.json.access_token);
}

export const c2bUrls = (origin: string, token: string) => ({
  confirmation: `${origin}/api/mobile-money/c2b/${token}/confirm`,
  validation: `${origin}/api/mobile-money/c2b/${token}/validate`
});

export async function darajaRegister(mode: string, s: MpesaSecrets | null, shortcode: string, origin: string, urlToken: string) {
  const token = await darajaToken(mode, s);
  const urls = c2bUrls(origin, urlToken);
  const r = await call(`${darajaBase(mode)}/mpesa/c2b/v2/registerurl`, {
    method: 'POST',
    headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
    // Completed: if our validation URL cannot be reached, Safaricom completes the payment anyway
    body: JSON.stringify({ ShortCode: shortcode, ResponseType: 'Completed', ConfirmationURL: urls.confirmation, ValidationURL: urls.validation })
  });
  const code = String(r.json?.ResponseCode ?? '');
  if (!r.ok || (code !== '0' && code !== '00000000')) throw new HttpError(400, why('Safaricom', r));
  return { urls, description: String(r.json?.ResponseDescription || 'Success') };
}

export async function darajaSimulate(s: MpesaSecrets | null, shortcode: string, kind: string, amount: number, msisdn: string, billRef: string) {
  const token = await darajaToken('test', s);
  const r = await call(`${darajaBase('test')}/mpesa/c2b/v2/simulate`, {
    method: 'POST',
    headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({
      ShortCode: Number(shortcode), CommandID: kind === 'till' ? 'CustomerBuyGoodsOnline' : 'CustomerPayBillOnline',
      Amount: Math.round(amount), Msisdn: Number(msisdn), BillRefNumber: kind === 'till' ? '' : billRef
    })
  });
  const code = String(r.json?.ResponseCode ?? '');
  if (!r.ok || (code !== '0' && code !== '00000000')) throw new HttpError(400, why('Safaricom', r));
  return { description: String(r.json?.ResponseDescription || 'Accepted'), conversation: r.json?.OriginatorCoversationID || r.json?.ConversationID || null };
}

// "20261122143005" -> "2026-11-22" (Kenya time, which is what Safaricom sends)
const transDate = (t: unknown) => {
  const m = String(t || '').match(/^(\d{4})(\d{2})(\d{2})/);
  return m ? `${m[1]}-${m[2]}-${m[3]}` : null;
};

// A C2B confirmation/validation body -> what the database records
export function parseC2B(body: any) {
  const name = [body?.FirstName, body?.MiddleName, body?.LastName].map((s) => String(s || '').trim()).filter(Boolean).join(' ');
  const phone = String(body?.MSISDN || '').trim();
  return {
    external_id: String(body?.TransID || '').trim(),
    amount: String(body?.TransAmount ?? '').trim(),
    account_ref: String(body?.BillRefNumber || '').trim().slice(0, 100),
    // v2 masks the number (2547****149); v1 sent a hash, which is no use to a person
    payer: (name || (/^[0-9*+ ]{6,20}$/.test(phone) ? phone : '')).slice(0, 200) || null,
    date: transDate(body?.TransTime),
    currency: 'KES',
    shortcode: String(body?.BusinessShortCode || '').trim()
  };
}

// ---------------------------------------------------------------- MTN MoMo (Collections)

export type MomoSecrets = { subscription_key?: string; api_key?: string };
export type MomoConfig = { api_user?: string; currency?: string; target_environment?: string; base_url?: string };
// A saved address is only used when it is an https host on mtn.com; anything else gets the standard host
const momoHostOk = (raw: string) => {
  try { const u = new URL(raw); return u.protocol === 'https:' && !u.username && !u.password && !u.port && u.hostname.toLowerCase().endsWith('.mtn.com'); } catch { return false; }
};
export const momoBase = (mode: string, config: MomoConfig) =>
  (config.base_url && momoHostOk(config.base_url) ? config.base_url : (mode === 'live' ? 'https://proxy.momoapi.mtn.com' : 'https://sandbox.momodeveloper.mtn.com')).replace(/\/+$/, '');

// Sandbox only: make an API user and key from the subscription key (live ones come from the MoMo partner portal)
export async function momoProvisionSandbox(subscriptionKey: string, callbackHost: string) {
  const user = randomUUID();
  const base = momoBase('test', {});
  const made = await call(`${base}/v1_0/apiuser`, {
    method: 'POST',
    headers: { 'X-Reference-Id': user, 'Ocp-Apim-Subscription-Key': subscriptionKey, 'Content-Type': 'application/json' },
    body: JSON.stringify({ providerCallbackHost: callbackHost })
  });
  if (made.status !== 201) throw new HttpError(400, made.status === 401 ? 'MoMo did not accept the subscription key. Use the Collections primary key from your MoMo developer profile.' : why('MoMo', made));
  const key = await call(`${base}/v1_0/apiuser/${user}/apikey`, { method: 'POST', headers: { 'Ocp-Apim-Subscription-Key': subscriptionKey } });
  if (key.status !== 201 || !key.json?.apiKey) throw new HttpError(400, why('MoMo', key));
  return { api_user: user, api_key: String(key.json.apiKey) };
}

async function momoToken(mode: string, config: MomoConfig, s: MomoSecrets | null) {
  if (!s?.subscription_key || !s?.api_key || !config.api_user) throw new HttpError(400, 'Add the MoMo subscription key, API user and API key first');
  const r = await call(`${momoBase(mode, config)}/collection/token/`, {
    method: 'POST',
    headers: { Authorization: `Basic ${Buffer.from(`${config.api_user}:${s.api_key}`).toString('base64')}`, 'Ocp-Apim-Subscription-Key': s.subscription_key }
  });
  if (!r.ok || !r.json?.access_token) throw new HttpError(400, r.status === 401 ? 'MoMo did not accept the API user and key' : why('MoMo', r));
  return String(r.json.access_token);
}

const momoEnv = (mode: string, config: MomoConfig) => config.target_environment || (mode === 'live' ? '' : 'sandbox');

export async function momoCheckKeys(mode: string, config: MomoConfig, s: MomoSecrets | null) {
  await momoToken(mode, config, s);
}

export async function momoRequestToPay(mode: string, config: MomoConfig, s: MomoSecrets | null, req: {
  reference_id: string; amount: number; currency: string; external_id: string; phone: string; callback: string; note: string;
}) {
  const token = await momoToken(mode, config, s);
  const r = await call(`${momoBase(mode, config)}/collection/v1_0/requesttopay`, {
    method: 'POST',
    headers: {
      Authorization: `Bearer ${token}`, 'X-Reference-Id': req.reference_id, 'X-Target-Environment': momoEnv(mode, config),
      'Ocp-Apim-Subscription-Key': s!.subscription_key!, 'Content-Type': 'application/json',
      // MoMo only calls back to the host registered for the API user, over https
      ...(req.callback.startsWith('https://') ? { 'X-Callback-Url': req.callback } : {})
    },
    body: JSON.stringify({
      amount: String(req.amount), currency: req.currency, externalId: req.external_id,
      payer: { partyIdType: 'MSISDN', partyId: req.phone },
      payerMessage: req.note.slice(0, 160), payeeNote: req.note.slice(0, 160)
    })
  });
  if (r.status !== 202) throw new HttpError(400, why('MoMo', r));
}

export async function momoStatus(mode: string, config: MomoConfig, s: MomoSecrets | null, referenceId: string) {
  const token = await momoToken(mode, config, s);
  const r = await call(`${momoBase(mode, config)}/collection/v1_0/requesttopay/${referenceId}`, {
    headers: { Authorization: `Bearer ${token}`, 'X-Target-Environment': momoEnv(mode, config), 'Ocp-Apim-Subscription-Key': s!.subscription_key! }
  });
  if (!r.ok || !r.json?.status) throw new HttpError(r.status === 404 ? 404 : 502, why('MoMo', r));
  return r.json as { status: string; amount?: string; currency?: string; financialTransactionId?: string; externalId?: string; reason?: any };
}

export const momoCallbackUrl = (origin: string, urlToken: string, referenceId: string) =>
  `${origin}/api/mobile-money/momo/${urlToken}?ref=${referenceId}`;

// Ask MoMo about one request and record the verified answer
export async function settleMomo(db: SupabaseClient, ctx: { url_token: string; mode: string; config: MomoConfig; secrets: MomoSecrets | null }, referenceId: string) {
  const st = await momoStatus(ctx.mode, ctx.config, ctx.secrets, referenceId);
  const reason = typeof st.reason === 'string' ? st.reason : st.reason?.message || st.reason?.code || null;
  return mmSrv(db, 'mm_srv_momo_result', {
    p_token: ctx.url_token, p_reference: referenceId,
    p_data: { status: st.status, amount: st.amount, currency: st.currency, financialTransactionId: st.financialTransactionId, reason }
  });
}
