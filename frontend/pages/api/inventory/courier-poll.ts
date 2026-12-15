import type { NextApiRequest, NextApiResponse } from 'next';
import { type DueLabel, sameSecret, serverKey, srvRpc, trackDue } from '@/lib/carrierServer';
import { wakeKey } from '@/lib/serverKeys';
import { RouteError, appOrigin, sendError } from '@/lib/serverDb';

// POST /api/inventory/courier-poll
// Called by pg_cron every 15 minutes through procure.courier_kick() with header X-Einvoice-Key, only when
// labels are due. Claims due labels, asks each courier where the parcel is, and records it. Status changes
// notify the customer (delivered) or the person who bought the label (problem, returned).

export const config = { maxDuration: 60 };

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
  try {
    const key = serverKey();
    const wake = wakeKey();
    if (!key) throw new RouteError('Courier tracking isn’t switched on for this server yet', 503);
    if (!sameSecret(String(req.headers['x-einvoice-key'] || ''), wake)) throw new RouteError('Not allowed', 403);
    const origin = appOrigin(req);
    const started = Date.now();
    let checked = 0; let failed = 0;
    while (Date.now() - started < 45000) {
      const due = await srvRpc<DueLabel[]>('courier_srv_due', { p_key: key, p_limit: 20 });
      if (!due?.length) break;
      for (const item of due) {
        const out = await trackDue(key, item, 'poll', origin);
        if (out.ok) checked += 1; else failed += 1;
      }
      if (due.length < 20) break;
    }
    return res.status(200).json({ checked, failed });
  } catch (err) {
    return sendError(res, err);
  }
}
