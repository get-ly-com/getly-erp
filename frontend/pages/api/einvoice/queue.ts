import type { NextApiRequest, NextApiResponse } from 'next';
import { Context, handle, HttpError, sameSecret, sendClaimed, serverKey, serviceClient, srv } from '@/lib/zatca/server';
import { wakeKey } from '@/lib/serverKeys';

// The retry queue. The database wakes this every 5 minutes when something is waiting
// (einvoice.kick_queue, through pg_cron and pg_net, with the X-Einvoice-Key header); a Vercel cron
// with "Authorization: Bearer $CRON_SECRET" works too. Each document is sent with the XML it was
// signed with. Simplified invoices due soonest go first, so reporting stays within ZATCA's 24 hours.

export const config = { maxDuration: 60 };

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  serverKey(); // 503 when e-invoicing isn't set up on this server
  const wake = wakeKey();
  const given = String(req.headers['x-einvoice-key'] || '');
  const cron = process.env.CRON_SECRET && sameSecret(String(req.headers.authorization || ''), `Bearer ${process.env.CRON_SECRET}`);
  if (!(given && sameSecret(given, wake)) && !cron) throw new HttpError(401, 'Not allowed');

  const db = serviceClient();
  const started = Date.now();
  const due = await srv<{ id: string; tenant_id: string }[]>(db, 'srv_due', { p_limit: 25 });
  const contexts = new Map<string, Context>();
  const done: { id: string; status: string }[] = [];
  for (const item of due) {
    if (Date.now() - started > 45000) break;
    try {
      if (!contexts.has(item.tenant_id)) contexts.set(item.tenant_id, await srv<Context>(db, 'srv_context', { p_tenant: item.tenant_id }));
      const claimed = await srv(db, 'srv_claim', { p_tenant: item.tenant_id, p_doc: item.id });
      if (!claimed) continue;
      const result = await sendClaimed(db, item.tenant_id, contexts.get(item.tenant_id)!, claimed);
      done.push({ id: item.id, status: result.status });
    } catch (err: any) {
      done.push({ id: item.id, status: `error: ${err?.message || err}` });
    }
  }
  res.json({ due: due.length, done });
});
