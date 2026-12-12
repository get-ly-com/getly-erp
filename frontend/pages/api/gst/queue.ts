import type { NextApiRequest, NextApiResponse } from 'next';
import { handle, HttpError, sameSecret, serverKey, serviceClient } from '@/lib/zatca/server';
import { Doc, GstContext, gstSrv, sendClaimed } from '@/lib/gstIrp/server';
import { wakeKey } from '@/lib/serverKeys';

// The IRP retry queue. einvoice.gst_kick (pg_cron, every minute) wakes this with the X-Einvoice-Key
// header when something is waiting: invoices queued automatically and earlier failures due again.

export const config = { maxDuration: 60 };

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  serverKey(); // 503 when e-invoicing isn't set up on this server
  const wake = wakeKey();
  const given = String(req.headers['x-einvoice-key'] || '');
  const cron = process.env.CRON_SECRET && sameSecret(String(req.headers.authorization || ''), `Bearer ${process.env.CRON_SECRET}`);
  if (!(given && sameSecret(given, wake)) && !cron) throw new HttpError(401, 'Not allowed');

  const db = serviceClient();
  const started = Date.now();
  const due = await gstSrv<{ id: string; tenant_id: string }[]>(db, 'gst_srv_due', { p_limit: 40 });
  const contexts = new Map<string, GstContext>();
  const done: { id: string; status: string }[] = [];
  for (const item of due) {
    if (Date.now() - started > 45000) break;
    try {
      if (!contexts.has(item.tenant_id)) contexts.set(item.tenant_id, await gstSrv<GstContext>(db, 'gst_srv_context', { p_tenant: item.tenant_id }));
      const claimed = await gstSrv<Doc | null>(db, 'gst_srv_claim', { p_tenant: item.tenant_id, p_doc: item.id });
      if (!claimed) continue;
      const result = await sendClaimed(db, item.tenant_id, contexts.get(item.tenant_id)!, claimed);
      done.push({ id: item.id, status: result.status });
    } catch (err: any) {
      done.push({ id: item.id, status: `error: ${err?.message || err}` });
    }
  }
  res.json({ due: due.length, done });
});
