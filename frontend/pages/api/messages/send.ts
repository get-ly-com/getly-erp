import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, appOrigin, limit, sendError, signedIn, subOf } from '@/lib/serverDb';
import { noStore } from '@/lib/serverRpc';
import { processMessageQueue } from '@/lib/msgServer';
import { sameSecret, serverKey } from '@/lib/waServer';
import { wakeKey } from '@/lib/serverKeys';

// POST /api/messages/send
// Works the messaging hub queue (core.msg_outbox): SMS through each company's own Twilio account,
// WhatsApp templates through Waboom or Meta, or simulated in test mode. Every module's messages
// (till receipts, tickets, bookings, invoices, staff alerts, sequence steps) come through here.
//   * pg_cron every minute through core.msg_kick(): header X-Einvoice-Key, all companies.
//   * An open screen (pushMessages in lib/msgClient): { tenant } with the person's sign-in token, that company only.

export const config = { maxDuration: 60 };

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  noStore(res);
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
  try {
    const key = serverKey('messaging');
    const wake = wakeKey();
    if (!key) throw new RouteError('Message sending isn’t switched on for this server yet', 503);
    const origin = appOrigin(req);

    const header = String(req.headers['x-einvoice-key'] || '');
    if (header) {
      if (!sameSecret(header, wake)) throw new RouteError('Not allowed', 403);
      return res.status(200).json(await processMessageQueue(key, null, origin, 45000));
    }

    const { token, tenant, db } = signedIn(req);
    limit(`msg-send:${subOf(token)}`, 30);
    const { data: pending, error } = await db.schema('core').rpc('msg_can_send', { p_tenant: tenant });
    if (error) throw new RouteError(error.message || 'Not found', error.code === '42501' ? 403 : 404);
    if (!pending) return res.status(200).json({ sent: 0, failed: 0 });
    return res.status(200).json(await processMessageQueue(key, tenant, origin, 20000));
  } catch (err) {
    return sendError(res, err);
  }
}
