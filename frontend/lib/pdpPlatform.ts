// France: the registered platforms (plateformes agréées, formerly PDP) Get-ly can send Factur-X / CII or UBL through
// (migrations 1071 and 1072). Each company brings its own platform account; its login lives in Vault and arrives
// here as `secrets`. Provider ids and credential kinds must match einvoice.itfr_secret_kinds in migration 1072.
// Sandbox first: a company's environment decides which address is used.
// The request shapes follow each platform's public API documentation; check them against the sandbox before
// a company switches to production.
import { LIFECYCLE, type FrFormat, type FrStatus } from '@/lib/frenchEinvoice';

export type FrProviderId = 'superpdp' | 'iopole' | 'b2brouter';
export type FrCreds = { environment: 'sandbox' | 'production'; secrets: Record<string, string | null> };
export type FrEvent = { code: string; status: FrStatus; at: string | null; message: string | null };
export type FrSendResult = { status: FrStatus; status_code: string | null; provider_ref: string | null; response?: unknown };
export type FrStatusResult = { status: FrStatus; status_code: string | null; lifecycle: FrEvent[]; response?: unknown };

export class PlatformError extends Error {
  status: number;
  detail: unknown;
  constructor(message: string, status = 502, detail: unknown = null) {
    super(message);
    this.status = status;
    this.detail = detail;
  }
}

type Adapter = {
  id: FrProviderId;
  name: string;
  docs: string;
  kinds: { id: string; label: string }[];
  ready: (c: FrCreds) => boolean;
  send: (xml: string, filename: string, format: FrFormat, c: FrCreds) => Promise<FrSendResult>;
  status: (ref: string, c: FrCreds) => Promise<FrStatusResult>;
};

const s = (c: FrCreds, k: string) => (c.secrets?.[k] || '').trim();

async function call(url: string, init: RequestInit, who: string): Promise<any> {
  let r: Response;
  try {
    r = await fetch(url, { ...init, signal: AbortSignal.timeout(25000) });
  } catch {
    throw new PlatformError(`${who} didn’t answer. Try again in a minute.`, 504);
  }
  const text = await r.text();
  let body: any = text;
  try { body = text ? JSON.parse(text) : null; } catch { /* plain text */ }
  if (r.status === 401 || r.status === 403) throw new PlatformError(`${who} refused the login. Check the platform login in the France company details.`, 400, body);
  if (!r.ok) {
    const msg = (body && (body.message || body.detail || body.error_description || body.error || body.title)) || `${who} answered ${r.status}`;
    throw new PlatformError(String(typeof msg === 'string' ? msg : JSON.stringify(msg)).slice(0, 500), r.status >= 500 ? 502 : 400, body);
  }
  return body;
}

async function oauthToken(url: string, c: FrCreds, who: string): Promise<string> {
  const out = await call(url, { method: 'POST', headers: { 'content-type': 'application/x-www-form-urlencoded', accept: 'application/json' },
    body: new URLSearchParams({ grant_type: 'client_credentials', client_id: s(c, 'client_id'), client_secret: s(c, 'client_secret') }).toString() }, who);
  if (!out?.access_token) throw new PlatformError(`${who} didn’t return a login token`, 502, out);
  return out.access_token;
}

// Lifecycle codes (200 to 213) found anywhere a platform puts them, oldest first
function eventsFrom(list: any[]): FrEvent[] {
  return (Array.isArray(list) ? list : []).map((e) => {
    const raw = String(e?.code ?? e?.status_code ?? e?.statusCode ?? e?.status ?? e?.lifecycle_code ?? '');
    const code = (raw.match(/\b2(0\d|1[0-3])\b/) || [])[0] || '';
    return code && LIFECYCLE[code]
      ? { code, status: LIFECYCLE[code].status, at: e?.date || e?.created_at || e?.createdAt || e?.timestamp || null, message: e?.message || e?.reason || e?.comment || null }
      : null;
  }).filter((e): e is FrEvent => !!e)
    .sort((a, b) => String(a.at || '').localeCompare(String(b.at || '')));
}
const latest = (events: FrEvent[], fallback: FrStatus): { status: FrStatus; status_code: string | null } => {
  const last = events[events.length - 1];
  return last ? { status: last.status, status_code: last.code } : { status: fallback, status_code: null };
};

// SUPER PDP: OAuth2 client credentials; the sandbox is a separate test company on the same API
const superpdp: Adapter = {
  id: 'superpdp',
  name: 'SUPER PDP',
  docs: 'https://www.superpdp.tech/documentation',
  kinds: [{ id: 'client_id', label: 'Client ID' }, { id: 'client_secret', label: 'Client secret' }],
  ready: (c) => Boolean(s(c, 'client_id') && s(c, 'client_secret')),
  async send(xml, _filename, _format, c) {
    const token = await oauthToken('https://api.superpdp.tech/oauth2/token', c, 'SUPER PDP');
    const out = await call('https://api.superpdp.tech/v1.beta/invoices', { method: 'POST',
      headers: { authorization: `Bearer ${token}`, 'content-type': 'application/xml', accept: 'application/json' }, body: xml }, 'SUPER PDP');
    const ev = latest(eventsFrom(out?.events || []), 'submitted');
    return { ...ev, provider_ref: out?.id != null ? String(out.id) : null, response: out };
  },
  async status(ref, c) {
    const token = await oauthToken('https://api.superpdp.tech/oauth2/token', c, 'SUPER PDP');
    const h = { authorization: `Bearer ${token}`, accept: 'application/json' };
    const out = await call(`https://api.superpdp.tech/v1.beta/invoice_events?invoice_id=${encodeURIComponent(ref)}`, { headers: h }, 'SUPER PDP');
    const lifecycle = eventsFrom(out?.data || out?.events || out || []);
    return { ...latest(lifecycle, 'submitted'), lifecycle, response: out };
  }
};

// Iopole: OAuth2 client credentials; invoices are uploaded as a file
const iopoleApi = (c: FrCreds) => (c.environment === 'production' ? 'https://api.iopole.com' : 'https://api.ppd.iopole.fr');
const iopoleAuth = (c: FrCreds) => (c.environment === 'production'
  ? 'https://auth.iopole.com/realms/iopole/protocol/openid-connect/token'
  : 'https://auth.ppd.iopole.fr/realms/iopole/protocol/openid-connect/token');
const iopole: Adapter = {
  id: 'iopole',
  name: 'Iopole',
  docs: 'https://api.iopole.com/docs',
  kinds: [{ id: 'client_id', label: 'Client ID' }, { id: 'client_secret', label: 'Client secret' }],
  ready: (c) => Boolean(s(c, 'client_id') && s(c, 'client_secret')),
  async send(xml, filename, _format, c) {
    const token = await oauthToken(iopoleAuth(c), c, 'Iopole');
    const form = new FormData();
    form.append('file', new Blob([xml], { type: 'application/xml' }), filename);
    const out = await call(`${iopoleApi(c)}/v1/invoice`, { method: 'POST', headers: { authorization: `Bearer ${token}`, accept: 'application/json' }, body: form }, 'Iopole');
    const d = out?.data || out;
    return { ...latest(eventsFrom(d?.statuses || []), 'submitted'), provider_ref: d?.invoiceId || d?.id || d?.uuid || null, response: out };
  },
  async status(ref, c) {
    const token = await oauthToken(iopoleAuth(c), c, 'Iopole');
    const out = await call(`${iopoleApi(c)}/v1/invoice/${encodeURIComponent(ref)}/status-history`, { headers: { authorization: `Bearer ${token}`, accept: 'application/json' } }, 'Iopole');
    const lifecycle = eventsFrom(out?.data || out?.statuses || out || []);
    return { ...latest(lifecycle, 'submitted'), lifecycle, response: out };
  }
};

// B2Brouter: API key and account id; the file is imported into the account, then sent
const b2bApi = (c: FrCreds) => (c.environment === 'production' ? 'https://app.b2brouter.net' : 'https://app-staging.b2brouter.net');
const b2brouter: Adapter = {
  id: 'b2brouter',
  name: 'B2Brouter',
  docs: 'https://developer.b2brouter.net',
  kinds: [{ id: 'api_key', label: 'API key' }, { id: 'account_id', label: 'Account ID' }],
  ready: (c) => Boolean(s(c, 'api_key') && s(c, 'account_id')),
  async send(xml, _filename, _format, c) {
    const h = { 'X-B2B-API-Key': s(c, 'api_key'), 'X-B2B-API-Version': '2025-01-01', accept: 'application/json' };
    const imported = await call(`${b2bApi(c)}/accounts/${encodeURIComponent(s(c, 'account_id'))}/invoices/import?send_after_import=true`,
      { method: 'POST', headers: { ...h, 'content-type': 'application/xml' }, body: xml }, 'B2Brouter');
    const inv = imported?.invoice || imported;
    return { status: 'submitted', status_code: '200', provider_ref: inv?.id != null ? String(inv.id) : null, response: imported };
  },
  async status(ref, c) {
    const out = await call(`${b2bApi(c)}/invoices/${encodeURIComponent(ref)}`,
      { headers: { 'X-B2B-API-Key': s(c, 'api_key'), 'X-B2B-API-Version': '2025-01-01', accept: 'application/json' } }, 'B2Brouter');
    const inv = out?.invoice || out;
    const lifecycle = eventsFrom(inv?.state_history || inv?.events || []);
    const state = String(inv?.state || '').toLowerCase();
    const fallback: FrStatus = /refus/.test(state) ? 'refused' : /error|reject/.test(state) ? 'rejected' : /paid/.test(state) ? 'paid' : /accept/.test(state) ? 'approved' : 'submitted';
    return { ...latest(lifecycle, fallback), lifecycle, response: out };
  }
};

export const PLATFORMS: Record<FrProviderId, Adapter> = { superpdp, iopole, b2brouter };

// For the settings screen: names, docs and which logins each needs (never the values)
export const platformList = () => Object.values(PLATFORMS).map(({ id, name, docs, kinds }) => ({ id, name, docs, kinds }));
