import type { NextApiRequest, NextApiResponse } from 'next';
import { handle, HttpError, sameSecret, serverKey, serviceClient } from '@/lib/zatca/server';
import { Claimed, FbrContext, fbrSrv, sendClaimed } from '@/lib/fbr/server';
import { wakeKey } from '@/lib/serverKeys';

// The FBR retry queue. einvoice.fbr_kick (pg_cron, every minute) wakes this with the X-Einvoice-Key
// header when something is waiting: till sales that couldn't be reported at the time (offline, or
// FBR was down), invoices queued automatically, and earlier failures due for another try.
// Till sales go first.

export const config = { maxDuration: 60 };

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  serverKey(); // 503 when e-invoicing isn't set up on this server
  const wake = wakeKey();
  const given = String(req.headers['x-einvoice-key'] || '');
  const cron = process.env.CRON_SECRET && sameSecret(String(req.headers.authorization || ''), `Bearer ${process.env.CRON_SECRET}`);
  if (!(given && sameSecret(given, wake)) && !cron) throw new HttpError(401, 'Not allowed');

  const db = serviceClient();
  const started = Date.now();
  const due = await fbrSrv<{ id: string; tenant_id: string; kind: string }[]>(db, 'fbr_srv_due', { p_limit: 40 });
  const contexts = new Map<string, FbrContext>();
  const done: { id: string; status: string }[] = [];
  for (const item of due) {
    if (Date.now() - started > 45000) break;
    try {
      if (!contexts.has(item.tenant_id)) contexts.set(item.tenant_id, await fbrSrv<FbrContext>(db, 'fbr_srv_context', { p_tenant: item.tenant_id }));
      const claimed = await fbrSrv<Claimed | null>(db, 'fbr_srv_claim', { p_tenant: item.tenant_id, p_doc: item.id });
      if (!claimed) continue;
      const result = await sendClaimed(db, item.tenant_id, contexts.get(item.tenant_id)!, claimed);
      done.push({ id: item.id, status: result.status });
    } catch (err: any) {
      done.push({ id: item.id, status: `error: ${err?.message || err}` });
    }
  }
  res.json({ due: due.length, done });
});
