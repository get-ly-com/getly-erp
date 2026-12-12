import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, limit, sendError, signedIn, subOf } from '@/lib/serverDb';
import { noStore } from '@/lib/serverRpc';
import { processQueue, sameSecret, serverKey } from '@/lib/waServer';
import { wakeKey } from '@/lib/serverKeys';

// POST /api/whatsapp/send
// Works the WhatsApp campaign queue: claims due messages, sends them through Meta's Graph API
// (/{phone_number_id}/messages), or simulates them in test mode, and records each result.
// Two callers:
//   * pg_cron, every minute, through marketing.wa_kick(): header X-Einvoice-Key, all companies.
//   * An open campaign page: { tenant } with the person's sign-in token, that company only.
// Consent is re-checked by the database just before each message is handed out.

export const config = { maxDuration: 60 };

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  noStore(res);
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
  try {
    const key = serverKey('messaging');
    const wake = wakeKey();
    if (!key) throw new RouteError('WhatsApp sending isn’t switched on for this server yet', 503);

    const header = String(req.headers['x-einvoice-key'] || '');
    if (header) {
      if (!sameSecret(header, wake)) throw new RouteError('Not allowed', 403);
      return res.status(200).json(await processQueue(key, null, 45000));
    }

    const { token, tenant, db } = signedIn(req);
    limit(`wa-send:${subOf(token)}`, 20);
    const { data: pending, error } = await db.schema('marketing').rpc('wa_can_send', { p_tenant: tenant });
    if (error) throw new RouteError(error.message || 'Not found', error.code === '42501' ? 403 : 404);
    if (!pending) return res.status(200).json({ sent: 0, failed: 0 });
    return res.status(200).json(await processQueue(key, tenant, 20000));
  } catch (err) {
    return sendError(res, err);
  }
}
