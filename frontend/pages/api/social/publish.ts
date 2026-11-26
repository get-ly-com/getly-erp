import type { NextApiRequest, NextApiResponse } from 'next';
import { NetError, publish } from '@/lib/socialNetworks';
import { freshConn, fromScheduler, srvClient } from '@/lib/socialServer';
import { noStore } from '@/lib/serverRpc';

// POST /api/social/publish
// pg_cron runs social.publish_kick() every 5 minutes; when a scheduled post is due on a connected
// account it posts here with the server key. Each claimed target is published through the
// network and marked posted, or failed (retried later, or the account is set to "reconnect").
// The demo company is never claimed.
export const config = { maxDuration: 60 };

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  noStore(res);
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
  if (!fromScheduler(req)) return res.status(403).json({ error: 'Not allowed' });
  const srv = srvClient();
  if (!srv) return res.status(503).json({ error: 'Publishing isn’t switched on for this server yet' });

  const started = Date.now();
  const done: { target: string; status: string }[] = [];
  try {
    const due = await srv<any[]>('social_srv_due', { p_limit: 20 });
    for (const item of due || []) {
      if (Date.now() - started > 45000) {
        await srv('social_srv_failed', { p_target: item.target, p_error: 'Ran out of time. We’ll try again.', p_retry: true, p_reconnect: false }).catch(() => undefined);
        continue;
      }
      try {
        const conn = await freshConn(srv, item);
        const out = await publish(conn, { body: item.body, link_url: item.link_url, image_url: item.image_url, title: item.title });
        await srv('social_srv_published', { p_target: item.target, p_external_id: out.external_id, p_url: out.url });
        done.push({ target: item.target, status: 'published' });
      } catch (err: any) {
        const net = err instanceof NetError ? err : new NetError('Something went wrong while posting. We’ll try again.', { retry: true });
        await srv('social_srv_failed', { p_target: item.target, p_error: net.message, p_retry: net.retry, p_reconnect: net.reconnect }).catch(() => undefined);
        done.push({ target: item.target, status: 'failed' });
      }
    }
    return res.status(200).json({ due: (due || []).length, done });
  } catch (err: any) {
    console.error('Social publishing failed:', err?.message || err);
    return res.status(500).json({ error: 'Something went wrong. Please try again.' });
  }
}
