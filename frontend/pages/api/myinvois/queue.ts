import type { NextApiRequest, NextApiResponse } from 'next';
import { handle, HttpError, sameSecret, serverKey, serviceClient } from '@/lib/zatca/server';
import { Claimed, MyContext, mySrv, pollClaimed, sendClaimed } from '@/lib/myinvois/server';
import { wakeKey } from '@/lib/serverKeys';

// The MyInvois queue. einvoice.my_kick (pg_cron, every minute) wakes this with the X-Einvoice-Key
// header when something is waiting: submitted documents whose validation result is due to be read,
// invoices queued automatically, and earlier failures due for another try. Results are read first.

export const config = { maxDuration: 60 };

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  serverKey(); // 503 when e-invoicing isn't set up on this server
  const wake = wakeKey();
  const given = String(req.headers['x-einvoice-key'] || '');
  const cron = process.env.CRON_SECRET && sameSecret(String(req.headers.authorization || ''), `Bearer ${process.env.CRON_SECRET}`);
  if (!(given && sameSecret(given, wake)) && !cron) throw new HttpError(401, 'Not allowed');

  const db = serviceClient();
  const started = Date.now();
  const due = await mySrv<{ id: string; tenant_id: string; status: string }[]>(db, 'my_srv_due', { p_limit: 40 });
  const contexts = new Map<string, MyContext>();
  const done: { id: string; status: string }[] = [];
  for (const item of due) {
    if (Date.now() - started > 45000) break;
    try {
      if (!contexts.has(item.tenant_id)) contexts.set(item.tenant_id, await mySrv<MyContext>(db, 'my_srv_context', { p_tenant: item.tenant_id }));
      const ctx = contexts.get(item.tenant_id)!;
      if (item.status === 'submitted') {
        const doc = await mySrv<Claimed | null>(db, 'my_srv_poll_claim', { p_tenant: item.tenant_id, p_doc: item.id });
        if (!doc) continue;
        done.push({ id: item.id, status: (await pollClaimed(db, item.tenant_id, ctx, doc)).status });
        continue;
      }
      const claimed = await mySrv<Claimed | null>(db, 'my_srv_claim', { p_tenant: item.tenant_id, p_doc: item.id });
      if (!claimed) continue;
      done.push({ id: item.id, status: (await sendClaimed(db, item.tenant_id, ctx, claimed)).status });
    } catch (err: any) {
      done.push({ id: item.id, status: `error: ${err?.message || err}` });
    }
  }
  res.json({ due: due.length, done });
});
