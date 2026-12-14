// Server only: WhatsApp campaign sending and webhook checks. The database functions it calls
// (marketing.wa_srv_*) need the messaging server key (lib/serverKeys), so the browser can never reach them.
import { createHmac, randomUUID, timingSafeEqual } from 'node:crypto';
import { serverRpc } from './serverRpc';
import { serviceKey, type ServerService } from './serverKeys';

export const GRAPH_VERSION = 'v26.0';
const GRAPH_URL = `https://graph.facebook.com/${GRAPH_VERSION}`;

// Meta's rate limit errors can arrive as HTTP 400. The send was refused, so retrying is safe.
const RATE_LIMIT_CODES = new Set([80007, 130429, 131056]);

// The p_key for a service's database functions (lib/serverKeys); '' when none is set
export const serverKey = (service: ServerService = 'messaging') => serviceKey(service);

export const sameSecret = (a: string, b: string) => {
  const x = Buffer.from(a || '');
  const y = Buffer.from(b || '');
  return x.length > 0 && x.length === y.length && timingSafeEqual(x, y);
};

// Meta signs the raw body with the app secret: "sha256=<hex>"
export const validSignature = (raw: Buffer, header: string | undefined, appSecret: string) => {
  if (!appSecret || !header || !header.startsWith('sha256=')) return false;
  const expected = 'sha256=' + createHmac('sha256', appSecret).update(raw).digest('hex');
  return sameSecret(header, expected);
};

export type Claimed = {
  id: string; tenant_id: string; to: string; template: string; language: string; parameters: string[];
  mode: 'test' | 'live'; phone_number_id: string | null; token: string | null;
  provider?: 'meta' | 'waboom'; vendor_uid?: string | null;
};

type Outcome = { wamid: string | null; simulated: boolean; error: string | null; retryable: boolean };

export const WABOOM_URL = 'https://dashboard.waboom.net/api';

// Waboom (dashboard.waboom.net): POST /api/{vendor_uid}/contact/send-template-message, Bearer token.
// Template variables go in as field_1, field_2, ... in body order.
async function sendWaboom(m: Claimed): Promise<Outcome> {
  if (!m.vendor_uid || !m.token) return { wamid: null, simulated: false, error: 'Waboom isn’t fully connected for this company', retryable: false };
  const body: Record<string, string> = {
    phone_number: m.to.replace(/^\+/, ''),
    template_name: m.template,
    template_language: m.language
  };
  m.parameters.forEach((text, i) => { body[`field_${i + 1}`] = text; });
  if (m.phone_number_id) body.from_phone_number_id = m.phone_number_id;
  let response: Response;
  try {
    response = await fetch(`${WABOOM_URL}/${encodeURIComponent(m.vendor_uid)}/contact/send-template-message`, {
      method: 'POST',
      headers: { Authorization: `Bearer ${m.token}`, 'Content-Type': 'application/json', Accept: 'application/json' },
      body: JSON.stringify(body),
      signal: AbortSignal.timeout(15000)
    });
  } catch (err: any) {
    const code = String(err?.cause?.code || '');
    if (/CERT|SSL|TLS/i.test(code)) {
      return { wamid: null, simulated: false, error: `Waboom’s server has an invalid security certificate (${code}), so the message was not sent to keep your API token safe. Ask Waboom to install a valid SSL certificate for dashboard.waboom.net.`, retryable: false };
    }
    return { wamid: null, simulated: false, error: `Could not reach Waboom: ${err?.message || 'no answer'}${code ? ` (${code})` : ''}`, retryable: false };
  }
  const out: any = await response.json().catch(() => null);
  if (!response.ok || out?.result !== 'success') {
    const text = out?.message || `Waboom returned HTTP ${response.status}`;
    return { wamid: null, simulated: false, error: String(text).slice(0, 500), retryable: response.status === 429 || response.status >= 500 };
  }
  const d = out?.data || {};
  const id = d.wamid || d.wa_message_id || d.log_uid || d.message_uid || `waboom.${randomUUID()}`;
  return { wamid: String(id), simulated: false, error: null, retryable: false };
}

export async function sendOne(m: Claimed): Promise<Outcome> {
  if (m.mode !== 'live') return { wamid: `test.${randomUUID()}`, simulated: true, error: null, retryable: false };
  if (m.provider === 'waboom') return sendWaboom(m);
  if (!m.phone_number_id || !m.token) return { wamid: null, simulated: false, error: 'WhatsApp isn’t fully connected for this company', retryable: false };
  let response: Response;
  try {
    response = await fetch(`${GRAPH_URL}/${m.phone_number_id}/messages`, {
      method: 'POST',
      headers: { Authorization: `Bearer ${m.token}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        messaging_product: 'whatsapp',
        to: m.to.replace(/^\+/, ''),
        type: 'template',
        template: {
          name: m.template,
          language: { code: m.language },
          ...(m.parameters.length ? { components: [{ type: 'body', parameters: m.parameters.map((text) => ({ type: 'text', text })) }] } : {})
        }
      }),
      signal: AbortSignal.timeout(15000)
    });
  } catch (err: any) {
    // A timeout may mean Meta did send it, so retrying could message the person twice
    return { wamid: null, simulated: false, error: `Could not reach WhatsApp: ${err?.message || 'no answer'}`, retryable: false };
  }
  const body: any = await response.json().catch(() => null);
  if (!response.ok) {
    const e = body?.error;
    const details = e?.error_data?.details;
    const text = e?.message ? (details && details !== e.message ? `${e.message}: ${details}` : e.message) : `WhatsApp returned HTTP ${response.status}`;
    return { wamid: null, simulated: false, error: String(text).slice(0, 500), retryable: response.status === 429 || response.status >= 500 || RATE_LIMIT_CODES.has(Number(e?.code || 0)) };
  }
  const id = body?.messages?.[0]?.id;
  if (!id) return { wamid: null, simulated: false, error: 'WhatsApp’s answer had no message id', retryable: false };
  return { wamid: String(id), simulated: false, error: null, retryable: false };
}

// Claims and sends batches until the queue is empty or the time budget runs out
export async function processQueue(key: string, tenant: string | null, budgetMs = 40000) {
  const started = Date.now();
  let sent = 0;
  let failed = 0;
  let rounds = 0;
  while (Date.now() - started < budgetMs && rounds < 50) {
    rounds += 1;
    const claim = await serverRpc<Claimed[]>('wa_srv_claim', { p_key: key, p_tenant: tenant, p_limit: 20 });
    if (!claim.ok) throw new Error(claim.error || 'The send queue couldn’t be read');
    const batch = claim.data || [];
    if (!batch.length) break;
    for (const m of batch) {
      const out = await sendOne(m);
      const saved = await serverRpc<string>('wa_srv_result', {
        p_key: key, p_id: m.id, p_wamid: out.wamid, p_simulated: out.simulated, p_error: out.error, p_retryable: out.retryable
      });
      if (out.error || !saved.ok) failed += 1; else sent += 1;
    }
  }
  return { sent, failed };
}

// Free-text reply inside WhatsApp's 24-hour window (the person has just messaged us), used by the
// staff front door (5440). Meta: type "text". Waboom (WhatsJet API): /contact/send-message.
export type ReplyContext = { provider: 'meta' | 'waboom'; phone_number_id: string | null; vendor_uid: string | null; token: string | null };

export async function sendText(c: ReplyContext, to: string, text: string): Promise<{ ok: boolean; error: string | null }> {
  const phone = to.replace(/^\+/, '');
  const body = text.slice(0, 4000);
  if (!c.token) return { ok: false, error: 'WhatsApp isn’t fully connected for this company' };
  try {
    const response = c.provider === 'waboom'
      ? await fetch(`${WABOOM_URL}/${encodeURIComponent(c.vendor_uid || '')}/contact/send-message`, {
          method: 'POST',
          headers: { Authorization: `Bearer ${c.token}`, 'Content-Type': 'application/json', Accept: 'application/json' },
          body: JSON.stringify({ phone_number: phone, message_body: body, ...(c.phone_number_id ? { from_phone_number_id: c.phone_number_id } : {}) }),
          signal: AbortSignal.timeout(15000)
        })
      : await fetch(`${GRAPH_URL}/${c.phone_number_id}/messages`, {
          method: 'POST',
          headers: { Authorization: `Bearer ${c.token}`, 'Content-Type': 'application/json' },
          body: JSON.stringify({ messaging_product: 'whatsapp', to: phone, type: 'text', text: { body, preview_url: false } }),
          signal: AbortSignal.timeout(15000)
        });
    if (!response.ok) return { ok: false, error: `WhatsApp returned HTTP ${response.status}` };
    return { ok: true, error: null };
  } catch (err: any) {
    return { ok: false, error: `Could not reach WhatsApp: ${err?.message || 'no answer'}` };
  }
}
