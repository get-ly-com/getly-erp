import type { NextApiRequest, NextApiResponse } from 'next';
import { NetError } from '@/lib/socialNetworks';
import { ALL_NETWORKS, fetchComments, fetchStats } from '@/lib/socialDispatch';
import { type Srv, freshConn, fromScheduler, srvClient } from '@/lib/socialServer';
import { noStore } from '@/lib/serverRpc';

// POST /api/social/sync
// pg_cron runs social.sync_kick() every 15 minutes. For each connected account this fetches new
// comments on the posts ErpJoy published in the last 30 days (X: mentions, paid tier only) and
// adds them to the inbox. social_srv_comments skips anything already there (by the network's id).
// It also fills in likes, comments, shares and views where the network gives them.
export const config = { maxDuration: 300 };
const TIME_BUDGET_MS = 120000;

// These also bring in people naming the account, so they are read even with no recent posts
const HAS_MENTIONS = ['x', 'bluesky', 'mastodon'];

// Results are a bonus: a problem here never stops the comments
async function saveStats(srv: Srv, conn: any, item: any) {
  const ids = (item.posts || []).map((p: any) => p.external_post_id);
  if (!ids.length) return;
  try {
    const stats = await fetchStats(conn, ids);
    if (stats.length) await srv('social_srv_stats', { p_account: item.account, p_items: stats });
  } catch (err: any) {
    console.error('Social results failed:', item.platform, err?.message || err);
  }
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  noStore(res);
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
  if (!fromScheduler(req)) return res.status(403).json({ error: 'Not allowed' });
  const srv = srvClient();
  if (!srv) return res.status(503).json({ error: 'Syncing isn’t switched on for this server yet' });

  const started = Date.now();
  const done: { account: string; added: number; error?: string }[] = [];
  try {
    // One account at a time, so none is marked as read before we get to it
    while (Date.now() - started < TIME_BUDGET_MS) {
      const [item] = (await srv<any[]>('social_srv_sync_list', { p_limit: 1, p_networks: ALL_NETWORKS })) || [];
      if (!item) break;
      if (!HAS_MENTIONS.includes(item.platform) && !(item.posts || []).length) {
        await srv('social_srv_comments', { p_account: item.account, p_items: [] });
        done.push({ account: item.account, added: 0 });
        continue;
      }
      try {
        const conn = await freshConn(srv, item);
        const comments = await fetchComments(conn, item.posts || [], item.since);
        const added = await srv<number>('social_srv_comments', { p_account: item.account, p_items: comments });
        await saveStats(srv, conn, item);
        done.push({ account: item.account, added });
      } catch (err: any) {
        const message = err instanceof NetError ? err.message : 'We couldn’t read new comments this time.';
        if (err instanceof NetError && err.reconnect) await srv('social_srv_reconnect', { p_account: item.account, p_error: message }).catch(() => undefined);
        else await srv('social_srv_comments', { p_account: item.account, p_items: [], p_error: message }).catch(() => undefined);
        done.push({ account: item.account, added: 0, error: message });
      }
    }
    return res.status(200).json({ accounts: done.length, done });
  } catch (err: any) {
    console.error('Social sync failed:', err?.message || err);
    return res.status(500).json({ error: 'Something went wrong. Please try again.' });
  }
}
