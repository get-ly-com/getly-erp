import type { NextApiRequest, NextApiResponse } from 'next';
import { shippoWebhook } from '@/lib/carriers/shippo';
import { type DueLabel, serverKey, srvRpc, trackDue } from '@/lib/carrierServer';
import { appOrigin } from '@/lib/serverDb';

// POST /api/inventory/courier-webhook?h=<hook token>
// Shippo "Track Updated" webhooks. The hook token (shown to admins in the courier settings) names the
// company. The status in the body is not trusted: we ask Shippo again with the company's own token and
// record that, so a forged call can at most make us check a parcel early. Answers fast (Shippo waits 3s).

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
  const key = serverKey();
  if (!key) return res.status(503).json({ error: 'Courier tracking isn’t switched on for this server yet' });
  const hook = String(req.query.h || '');
  if (!/^[0-9a-f]{48}$/.test(hook)) return res.status(401).json({ error: 'Not allowed' });
  const event = shippoWebhook(req.body);
  if (!event) return res.status(200).json({ ignored: true });
  try {
    const item = await srvRpc<DueLabel | null>('courier_srv_hook', { p_key: key, p_hook: hook, p_tracking: event.tracking_number });
    if (!item) return res.status(200).json({ ignored: true });
    const out = await trackDue(key, item, 'webhook', appOrigin(req));
    return res.status(200).json({ ok: out.ok });
  } catch (err: any) {
    const status = err?.status === 403 ? 401 : 200; // anything but a bad token: say OK, the poller catches up
    return res.status(status).json(status === 401 ? { error: 'Not allowed' } : { ok: false });
  }
}
