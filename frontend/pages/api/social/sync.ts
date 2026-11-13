import type { NextApiRequest, NextApiResponse } from 'next';
import { NetError, fetchComments } from '@/lib/socialNetworks';
import { freshConn, fromScheduler, srvClient } from '@/lib/socialServer';
import { noStore } from '@/lib/serverRpc';

// POST /api/social/sync
// pg_cron runs social.sync_kick() every 15 minutes. For each connected account this fetches new
// comments on the posts Get-ly published in the last 30 days (X: mentions, paid tier only) and
// adds them to the inbox. social_srv_comments skips anything already there (by the network's id).
export const config = { maxDuration: 60 };

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  noStore(res);
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
  if (!fromScheduler(req)) return res.status(403).json({ error: 'Not allowed' });
  const srv = srvClient();
  if (!srv) return res.status(503).json({ error: 'Syncing isn’t switched on for this server yet' });

  const started = Date.now();
  const done: { account: string; added: number; error?: string }[] = [];
  try {
    const list = await srv<any[]>('social_srv_sync_list', { p_limit: 25 });
    for (const item of list || []) {
      if (Date.now() - started > 45000) break;
      if (item.platform !== 'x' && !(item.posts || []).length) {
        await srv('social_srv_comments', { p_account: item.account, p_items: [] });
        done.push({ account: item.account, added: 0 });
        continue;
      }
      try {
        const conn = await freshConn(srv, item);
        const comments = await fetchComments(conn, item.posts || [], item.since);
        const added = await srv<number>('social_srv_comments', { p_account: item.account, p_items: comments });
        done.push({ account: item.account, added });
      } catch (err: any) {
        const message = err instanceof NetError ? err.message : 'We couldn’t read new comments this time.';
        if (err instanceof NetError && err.reconnect) await srv('social_srv_reconnect', { p_account: item.account, p_error: message }).catch(() => undefined);
        else await srv('social_srv_comments', { p_account: item.account, p_items: [], p_error: message }).catch(() => undefined);
        done.push({ account: item.account, added: 0, error: message });
      }
    }
    return res.status(200).json({ accounts: (list || []).length, done });
  } catch (err: any) {
    console.error('Social sync failed:', err?.message || err);
    return res.status(500).json({ error: 'Something went wrong. Please try again.' });
  }
}
