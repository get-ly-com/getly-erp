// Server only: SMS campaign sending through each company's own Twilio account, and Twilio's
// webhook signature check. The database functions (marketing.sms_srv_*) need the server key
// (EINVOICE_SERVER_KEY), so the browser can never reach them or the auth token they hand out.
import { createHmac, randomUUID } from 'node:crypto';
import { serverRpc } from './serverRpc';
import { sameSecret } from './waServer';

export { sameSecret, serverKey } from './waServer';

const TWILIO = 'https://api.twilio.com/2010-04-01';

// Twilio signs: base64(HMAC-SHA1(auth token, full URL + every POST field name and value, sorted by name))
export const validTwilioSignature = (url: string, params: Record<string, string>, header: string | undefined, token: string) => {
  if (!token || !header) return false;
  const data = Object.keys(params).sort().reduce((acc, key) => acc + key + params[key], url);
  const expected = createHmac('sha1', token).update(Buffer.from(data, 'utf8')).digest('base64');
  return sameSecret(header, expected);
};

export type SmsClaimed = {
  id: string; tenant_id: string; to: string; body: string; mode: 'test' | 'live';
  account_sid: string | null; from: string | null; messaging_service_sid: string | null; token: string | null;
};

type Outcome = { sid: string | null; simulated: boolean; segments: number | null; error: string | null; retryable: boolean };

// GSM-7 texts fit 160 characters per part (153 when split); anything else 70 (67)
const segmentsOf = (text: string) => {
  const gsm = /^[\n\r A-Za-z0-9@£$¥èéùìòÇØøÅå_ÆæßÉ!"#%&'()*+,\-./:;<=>?¡ÄÖÑÜ§¿äöñüà^{}\\[~\]|€]*$/.test(text);
  const one = gsm ? 160 : 70;
  const part = gsm ? 153 : 67;
  return text.length <= one ? 1 : Math.ceil(text.length / part);
};

export async function sendSms(m: SmsClaimed, callbackUrl: string): Promise<Outcome> {
  if (m.mode !== 'live') return { sid: `test.${randomUUID()}`, simulated: true, segments: segmentsOf(m.body), error: null, retryable: false };
  if (!m.account_sid || !m.token || (!m.from && !m.messaging_service_sid)) {
    return { sid: null, simulated: false, segments: null, error: 'Twilio isn’t fully connected for this company', retryable: false };
  }
  const form = new URLSearchParams({ To: m.to, Body: m.body, StatusCallback: callbackUrl });
  if (m.messaging_service_sid) form.set('MessagingServiceSid', m.messaging_service_sid); else form.set('From', m.from as string);
  let response: Response;
  try {
    response = await fetch(`${TWILIO}/Accounts/${m.account_sid}/Messages.json`, {
      method: 'POST',
      headers: {
        Authorization: `Basic ${Buffer.from(`${m.account_sid}:${m.token}`).toString('base64')}`,
        'Content-Type': 'application/x-www-form-urlencoded'
      },
      body: form.toString(),
      signal: AbortSignal.timeout(15000)
    });
  } catch (err: any) {
    // A timeout may mean Twilio did take it, so retrying could text the person twice
    return { sid: null, simulated: false, segments: null, error: `Could not reach Twilio: ${err?.message || 'no answer'}`, retryable: false };
  }
  const body: any = await response.json().catch(() => null);
  if (!response.ok) {
    const text = body?.message ? `${body.message}${body.code ? ` (error ${body.code})` : ''}` : `Twilio returned HTTP ${response.status}`;
    return { sid: null, simulated: false, segments: null, error: String(text).slice(0, 500), retryable: response.status === 429 || response.status >= 500 || Number(body?.code) === 20429 };
  }
  if (!body?.sid) return { sid: null, simulated: false, segments: null, error: 'Twilio’s answer had no message id', retryable: false };
  return { sid: String(body.sid), simulated: false, segments: Number(body.num_segments) || segmentsOf(m.body), error: null, retryable: false };
}

// Claims and sends batches until the queue is empty or the time budget runs out
export async function processSmsQueue(key: string, tenant: string | null, origin: string, budgetMs = 40000) {
  const started = Date.now();
  let sent = 0;
  let failed = 0;
  let rounds = 0;
  while (Date.now() - started < budgetMs && rounds < 50) {
    rounds += 1;
    const claim = await serverRpc<SmsClaimed[]>('sms_srv_claim', { p_key: key, p_tenant: tenant, p_limit: 20 });
    if (!claim.ok) throw new Error(claim.error || 'The send queue couldn’t be read');
    const batch = claim.data || [];
    if (!batch.length) break;
    for (const m of batch) {
      const out = await sendSms(m, `${origin}/api/sms/webhook/${m.tenant_id}`);
      const saved = await serverRpc<string>('sms_srv_result', {
        p_key: key, p_id: m.id, p_sid: out.sid, p_simulated: out.simulated, p_segments: out.segments, p_error: out.error, p_retryable: out.retryable
      });
      if (out.error || !saved.ok) failed += 1; else sent += 1;
    }
  }
  return { sent, failed };
}
