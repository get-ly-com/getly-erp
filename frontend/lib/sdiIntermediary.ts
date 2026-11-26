// Italy: the SDI intermediaries Get-ly can send FatturaPA files through (migrations 1070 and 1072).
// Each company brings its own intermediary account; logins live in Vault and arrive here as `secrets`.
// The provider ids and credential kinds must match einvoice.itfr_secret_kinds in migration 1072.
// Sandbox first: a company's environment decides which address is used.
import { RECEIPTS, type SdiStatus } from '@/lib/fatturapa';

export type ItProviderId = 'acube' | 'openapi';
export type ItCreds = { environment: 'sandbox' | 'production'; secrets: Record<string, string | null> };
export type ItReceipt = { type: string; at: string | null; message: string | null };
export type SendResult = { status: SdiStatus; provider_ref: string | null; sdi_id: string | null; message?: string | null; response?: unknown };
export type StatusResult = { status: SdiStatus; sdi_id: string | null; receipts: ItReceipt[]; response?: unknown };

export class IntermediaryError extends Error {
  status: number;
  detail: unknown;
  constructor(message: string, status = 502, detail: unknown = null) {
    super(message);
    this.status = status;
    this.detail = detail;
  }
}

type Adapter = {
  id: ItProviderId;
  name: string;
  docs: string;
  kinds: { id: string; label: string }[];
  ready: (c: ItCreds) => boolean;
  send: (xml: string, filename: string, c: ItCreds) => Promise<SendResult>;
  status: (ref: string, c: ItCreds) => Promise<StatusResult>;
};

const s = (c: ItCreds, k: string) => (c.secrets?.[k] || '').trim();

async function call(url: string, init: RequestInit, who: string): Promise<any> {
  let r: Response;
  try {
    r = await fetch(url, { ...init, signal: AbortSignal.timeout(25000) });
  } catch {
    throw new IntermediaryError(`${who} didn’t answer. Try again in a minute.`, 504);
  }
  const text = await r.text();
  let body: any = text;
  try { body = text ? JSON.parse(text) : null; } catch { /* plain text or XML */ }
  if (r.status === 401 || r.status === 403) throw new IntermediaryError(`${who} refused the login. Check the intermediary login in the Italy company details.`, 400, body);
  if (!r.ok) {
    const msg = (body && (body.message || body.detail || body.error || body['hydra:description'])) || `${who} answered ${r.status}`;
    throw new IntermediaryError(String(msg).slice(0, 500), r.status >= 500 ? 502 : 400, body);
  }
  return body;
}

// Receipt codes (RC, MC, NS, NE, DT, AT) found in an intermediary's list of SDI notifications
function receiptsFrom(list: any[]): ItReceipt[] {
  return (Array.isArray(list) ? list : []).map((n) => {
    const raw = String(n?.type || n?.notification_type || n?.tipo || n?.code || '').toUpperCase();
    const type = Object.keys(RECEIPTS).find((k) => raw === k || raw.startsWith(`${k}_`) || raw.endsWith(`_${k}`)) || raw;
    return { type, at: n?.created_at || n?.date || n?.received_at || null, message: n?.message || n?.description || n?.descrizione || null };
  }).filter((r) => r.type);
}

// The latest final receipt decides the status; otherwise the file is still with SDI
function statusFrom(receipts: ItReceipt[], fallback: SdiStatus): SdiStatus {
  const last = [...receipts].reverse().find((r) => RECEIPTS[r.type]);
  return last ? RECEIPTS[last.type].status : fallback;
}

const acube: Adapter = {
  id: 'acube',
  name: 'A-Cube',
  docs: 'https://docs.acubeapi.com/documentation/italy/gov-it/',
  kinds: [{ id: 'username', label: 'A-Cube login email' }, { id: 'password', label: 'A-Cube password' }, { id: 'webhook_secret', label: 'Webhook secret (optional)' }],
  ready: (c) => Boolean(s(c, 'username') && s(c, 'password')),
  async send(xml, _filename, c) {
    const token = await acubeToken(c);
    const out = await call(`${acubeApi(c)}/invoices`, { method: 'POST', headers: { authorization: `Bearer ${token}`, 'content-type': 'application/xml', accept: 'application/json' }, body: xml }, 'A-Cube');
    return { status: 'sent', provider_ref: out?.uuid || out?.id || null, sdi_id: out?.sdi_file_id || null, response: out };
  },
  async status(ref, c) {
    const token = await acubeToken(c);
    const h = { authorization: `Bearer ${token}`, accept: 'application/json' };
    const inv = await call(`${acubeApi(c)}/invoices/${encodeURIComponent(ref)}`, { headers: h }, 'A-Cube');
    const notes = await call(`${acubeApi(c)}/invoices/${encodeURIComponent(ref)}/notifications`, { headers: h }, 'A-Cube').catch(() => []);
    const receipts = receiptsFrom(Array.isArray(notes) ? notes : notes?.['hydra:member'] || notes?.data || []);
    const marking = String(inv?.marking || '').toLowerCase();
    const fallback: SdiStatus = marking.includes('reject') ? 'rejected' : marking === 'delivered' ? 'delivered' : marking.includes('not') ? 'not_delivered' : 'sent';
    return { status: statusFrom(receipts, fallback), sdi_id: inv?.sdi_file_id || inv?.sdi_id || null, receipts, response: inv };
  }
};
const acubeApi = (c: ItCreds) => (c.environment === 'production' ? 'https://api.acubeapi.com' : 'https://api-sandbox.acubeapi.com');
async function acubeToken(c: ItCreds): Promise<string> {
  const host = c.environment === 'production' ? 'https://common.api.acubeapi.com' : 'https://common-sandbox.api.acubeapi.com';
  const out = await call(`${host}/login`, { method: 'POST', headers: { 'content-type': 'application/json', accept: 'application/json' },
    body: JSON.stringify({ email: s(c, 'username'), password: s(c, 'password') }) }, 'A-Cube');
  if (!out?.token) throw new IntermediaryError('A-Cube didn’t return a login token', 502, out);
  return out.token;
}

const openapi: Adapter = {
  id: 'openapi',
  name: 'Openapi (SDI)',
  docs: 'https://console.openapi.com/apis/sdi/documentation',
  kinds: [{ id: 'username', label: 'Openapi account email' }, { id: 'api_key', label: 'Openapi token' }, { id: 'webhook_secret', label: 'Webhook secret (optional)' }],
  ready: (c) => Boolean(s(c, 'api_key')),
  async send(xml, filename, c) {
    const out = await call(`${openapiApi(c)}/invoices`, { method: 'POST',
      headers: { authorization: `Bearer ${s(c, 'api_key')}`, 'content-type': 'application/xml', accept: 'application/json', 'x-filename': filename }, body: xml }, 'Openapi');
    const d = out?.data || out;
    return { status: 'sent', provider_ref: d?.uuid || d?.id || null, sdi_id: d?.sdi_id || d?.identificativo_sdi || null, response: out };
  },
  async status(ref, c) {
    const out = await call(`${openapiApi(c)}/invoices/${encodeURIComponent(ref)}`, { headers: { authorization: `Bearer ${s(c, 'api_key')}`, accept: 'application/json' } }, 'Openapi');
    const d = out?.data || out;
    const receipts = receiptsFrom(d?.notifications || d?.notifiche || []);
    return { status: statusFrom(receipts, 'sent'), sdi_id: d?.sdi_id || d?.identificativo_sdi || null, receipts, response: out };
  }
};
const openapiApi = (c: ItCreds) => (c.environment === 'production' ? 'https://sdi.openapi.it' : 'https://test.sdi.openapi.it');

export const INTERMEDIARIES: Record<ItProviderId, Adapter> = { acube, openapi };

// For the settings screen: names, docs and which logins each needs (never the values)
export const intermediaryList = () => Object.values(INTERMEDIARIES).map(({ id, name, docs, kinds }) => ({ id, name, docs, kinds }));
