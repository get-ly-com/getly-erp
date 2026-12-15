import type { NextApiRequest, NextApiResponse } from 'next';
import { Ctx, context, dianPoll, runDirect, Scheme } from '@/lib/einvoiceDirect/run';
import { handle, HttpError, sameSecret, serverKey, serviceClient, srv } from '@/lib/zatca/server';
import { wakeKey } from '@/lib/serverKeys';

// The automatic queue for Spain (VERI*FACTU), Greece (myDATA) and Colombia (DIAN), migration 1119.
// einvoice.direct_kick (pg_cron, every minute) wakes this with the X-Einvoice-Key header when something is due:
// invoices and credit notes queued when they were issued, earlier failures due for another try (1, 4, 9 ... minutes,
// up to 6 hours, 12 tries), and Colombian test-set sends waiting for DIAN's verdict. Same pattern as /api/myinvois/queue.

export const config = { maxDuration: 60 };

type Due = { id: string; tenant_id: string; scheme: Scheme; status: string; invoice_id: string; credit_note_id: string | null };

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  serverKey(); // 503 when e-invoicing isn't set up on this server
  const wake = wakeKey();
  const given = String(req.headers['x-einvoice-key'] || '');
  const cron = process.env.CRON_SECRET && sameSecret(String(req.headers.authorization || ''), `Bearer ${process.env.CRON_SECRET}`);
  if (!(given && sameSecret(given, wake)) && !cron) throw new HttpError(401, 'Not allowed');

  const db = serviceClient();
  const started = Date.now();
  const due = await srv<Due[]>(db, 'srv_direct_due', { p_limit: 30 });
  const contexts = new Map<string, Ctx>();
  const done: { id: string; status: string }[] = [];
  for (const item of due) {
    if (Date.now() - started > 45000) break;
    try {
      const k = `${item.tenant_id}|${item.scheme}`;
      if (!contexts.has(k)) contexts.set(k, await context(db, item.tenant_id, item.scheme));
      const ctx = contexts.get(k)!;
      const out = item.status === 'submitted' && item.scheme === 'dian'
        ? await dianPoll(db, item.tenant_id, item.id, ctx)
        : await runDirect(db, item.tenant_id, item.scheme, item.invoice_id, item.credit_note_id, ctx);
      done.push({ id: item.id, status: out.status });
    } catch (err: any) {
      done.push({ id: item.id, status: `error: ${err?.message || err}` });
    }
  }
  res.json({ due: due.length, done });
});
