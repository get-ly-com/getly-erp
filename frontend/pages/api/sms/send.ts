import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, appOrigin, limit, sendError, signedIn, subOf } from '@/lib/serverDb';
import { noStore } from '@/lib/serverRpc';
import { processSmsQueue, sameSecret, serverKey } from '@/lib/smsServer';
import { wakeKey } from '@/lib/serverKeys';

// POST /api/sms/send
// Works the SMS campaign queue: claims due texts, sends them through the company's own Twilio account,
// or simulates them in test mode, and records each result. Two callers:
//   * pg_cron, every minute, through marketing.sms_kick(): header X-Einvoice-Key, all companies.
//   * An open SMS page: { tenant } with the person's sign-in token, that company only.
// Consent is re-checked by the database just before each text is handed out.

export const config = { maxDuration: 60 };

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  noStore(res);
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
  try {
    const key = serverKey('messaging');
    const wake = wakeKey();
    if (!key) throw new RouteError('SMS sending isn’t switched on for this server yet', 503);
    const origin = appOrigin(req);

    const header = String(req.headers['x-einvoice-key'] || '');
    if (header) {
      if (!sameSecret(header, wake)) throw new RouteError('Not allowed', 403);
      return res.status(200).json(await processSmsQueue(key, null, origin, 45000));
    }

    const { token, tenant, db } = signedIn(req);
    limit(`sms-send:${subOf(token)}`, 20);
    const { data: pending, error } = await db.schema('marketing').rpc('sms_can_send', { p_tenant: tenant });
    if (error) throw new RouteError(error.message || 'Not found', error.code === '42501' ? 403 : 404);
    if (!pending) return res.status(200).json({ sent: 0, failed: 0 });
    return res.status(200).json(await processSmsQueue(key, tenant, origin, 20000));
  } catch (err) {
    return sendError(res, err);
  }
}
