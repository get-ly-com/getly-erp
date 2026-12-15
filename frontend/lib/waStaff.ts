// Server only: the WhatsApp front door (migration 5440). Staff messages in a webhook payload run as
// job updates in the database (marketing.wa_srv_staff); each answer goes back to the staff member.
// Never throws: the webhook must still answer 200 so WhatsApp doesn't resend (repeats are ignored anyway).
import { serverRpc } from './serverRpc';
import { sendText, type ReplyContext } from './waServer';

type Reply = { to: string; text: string };

export async function handleStaffMessages(key: string, tenant: string, payload: unknown): Promise<number> {
  const run = await serverRpc<Reply[]>('wa_srv_staff', { p_key: key, p_tenant: tenant, p_payload: payload });
  const replies = run.ok && Array.isArray(run.data) ? run.data.filter((r) => r?.to && r?.text) : [];
  if (!run.ok) console.error('wa_srv_staff failed', run.status, run.error);
  if (!replies.length) return 0;
  const ctx = await serverRpc<ReplyContext | null>('wa_srv_reply_context', { p_key: key, p_tenant: tenant });
  if (!ctx.ok || !ctx.data) return 0;
  let sent = 0;
  for (const r of replies) {
    const out = await sendText(ctx.data, r.to, r.text);
    if (out.ok) sent += 1; else console.error('WhatsApp staff reply not sent', out.error);
  }
  return sent;
}
