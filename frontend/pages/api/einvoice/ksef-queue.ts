import type { NextApiRequest, NextApiResponse } from 'next';
import { Claimed, KsefContext, processClaimed } from '@/lib/ksef/server';
import { handle, HttpError, sameSecret, serverKey, serviceClient, srv } from '@/lib/zatca/server';
import { wakeKey } from '@/lib/serverKeys';

// The KSeF background queue: retries failed sends (with back-off), checks documents KSeF is still
// verifying, and fetches UPO receipts that weren't ready at send time. The database wakes it every
// 5 minutes when something is waiting (einvoice.ksef_kick, through pg_cron and pg_net, with the
// X-Einvoice-Key header); "Authorization: Bearer $CRON_SECRET" works too.

export const config = { maxDuration: 60 };

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  serverKey(); // 503 when e-invoicing isn't set up on this server
  const wake = wakeKey();
  const given = String(req.headers['x-einvoice-key'] || '');
  const cron = process.env.CRON_SECRET && sameSecret(String(req.headers.authorization || ''), `Bearer ${process.env.CRON_SECRET}`);
  if (!(given && sameSecret(given, wake)) && !cron) throw new HttpError(401, 'Not allowed');

  const db = serviceClient();
  const started = Date.now();
  const due = await srv<{ id: string; tenant_id: string }[]>(db, 'srv_ksef_due', { p_limit: 25 });
  const contexts = new Map<string, KsefContext>();
  const done: { id: string; status: string }[] = [];
  for (const item of due) {
    if (Date.now() - started > 40000) break;
    try {
      if (!contexts.has(item.tenant_id)) contexts.set(item.tenant_id, await srv<KsefContext>(db, 'srv_ksef_context', { p_tenant: item.tenant_id }));
      let claimed = await srv<Claimed | null>(db, 'srv_ksef_claim', { p_tenant: item.tenant_id, p_doc: item.id });
      if (!claimed) {
        const upo = await srv<any>(db, 'srv_ksef_claim_upo', { p_tenant: item.tenant_id, p_doc: item.id });
        if (upo) claimed = { ...upo, status: 'accepted', xml: '', number: '', invoice_ref: 'x', attempts: 0, has_upo: false };
      }
      if (!claimed) continue;
      const result = await processClaimed(db, item.tenant_id, contexts.get(item.tenant_id)!, claimed, { waitMs: 8000 });
      done.push({ id: item.id, status: result.status });
    } catch (err: any) {
      done.push({ id: item.id, status: `error: ${err?.message || err}` });
    }
  }
  res.json({ due: due.length, done });
});
