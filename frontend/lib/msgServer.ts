// Server only: sends the messaging hub's SMS and WhatsApp rows (core.msg_outbox, migration 1570).
// Reuses the campaign senders: sendSms (company's own Twilio) and sendOne (Waboom or Meta WhatsApp templates).
// Email rows never come here; the database hands them to marketing.sends, which Resend delivers.
import { serverRpc } from './serverRpc';
import { sendSms } from './smsServer';
import { sendOne } from './waServer';

type Claimed = {
  id: string; channel: 'sms' | 'whatsapp'; tenant_id: string; to: string; mode: 'test' | 'live'; token: string | null;
  // sms
  body?: string; account_sid?: string | null; from?: string | null; messaging_service_sid?: string | null;
  // whatsapp
  template?: string; language?: string; parameters?: string[]; provider?: 'meta' | 'waboom'; vendor_uid?: string | null; phone_number_id?: string | null;
};

async function sendClaimed(m: Claimed, origin: string) {
  if (m.channel === 'sms') {
    const out = await sendSms({
      id: m.id, tenant_id: m.tenant_id, to: m.to, body: m.body || '', mode: m.mode,
      account_sid: m.account_sid ?? null, from: m.from ?? null, messaging_service_sid: m.messaging_service_sid ?? null, token: m.token
    }, `${origin}/api/sms/webhook/${m.tenant_id}`);
    return { id: out.sid, simulated: out.simulated, error: out.error, retryable: out.retryable };
  }
  const out = await sendOne({
    id: m.id, tenant_id: m.tenant_id, to: m.to, template: m.template || '', language: m.language || 'en',
    parameters: Array.isArray(m.parameters) ? m.parameters : [], mode: m.mode, phone_number_id: m.phone_number_id ?? null,
    token: m.token, provider: m.provider, vendor_uid: m.vendor_uid ?? null
  });
  return { id: out.wamid, simulated: out.simulated, error: out.error, retryable: out.retryable };
}

// Claims and sends batches until nothing is due or the time budget runs out
export async function processMessageQueue(key: string, tenant: string | null, origin: string, budgetMs = 40000) {
  const started = Date.now();
  let sent = 0;
  let failed = 0;
  let rounds = 0;
  while (Date.now() - started < budgetMs && rounds < 50) {
    rounds += 1;
    const claim = await serverRpc<Claimed[]>('msg_srv_claim', { p_key: key, p_tenant: tenant, p_limit: 20 });
    if (!claim.ok) throw new Error(claim.error || 'The message queue couldn’t be read');
    const batch = claim.data || [];
    if (!batch.length) break;
    for (const m of batch) {
      let out: { id: string | null; simulated: boolean; error: string | null; retryable: boolean };
      try {
        out = await sendClaimed(m, origin);
      } catch (err: any) {
        out = { id: null, simulated: false, error: String(err?.message || 'Sending failed').slice(0, 500), retryable: false };
      }
      const saved = await serverRpc<string>('msg_srv_result', {
        p_key: key, p_id: m.id, p_provider_id: out.id, p_simulated: out.simulated, p_error: out.error, p_retryable: out.retryable
      });
      if (out.error || !saved.ok) failed += 1; else sent += 1;
    }
  }
  return { sent, failed };
}
