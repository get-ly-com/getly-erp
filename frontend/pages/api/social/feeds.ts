import type { NextApiRequest, NextApiResponse } from 'next';
import { isFeed, readFeed } from '@/lib/socialFeed';
import { TooBig, publicFetch } from '@/lib/socialFetch';
import { fromScheduler, srvClient } from '@/lib/socialServer';
import { noStore } from '@/lib/serverRpc';

// POST /api/social/feeds
// pg_cron runs social.feed_kick() every 30 minutes and posts here when a feed is due. New items become
// draft or scheduled posts; the database remembers what it has seen and makes at most 3 posts a check.
export const config = { maxDuration: 300 };
const TIME_BUDGET_MS = 120000;
const SIDE_BY_SIDE = 10;
type Due = { feed: string; url: string };
const read = publicFetch({ redirects: 3 });

async function look(url: string) {
  let res: Response;
  try {
    res = await read(url, { headers: { Accept: 'application/rss+xml, application/atom+xml, application/xml, text/xml, */*;q=0.5' } });
  } catch (err) {
    return { items: [], error: err instanceof TooBig ? 'The feed is too big to read' : 'We couldn’t reach that address' };
  }
  if (!res.ok) return { items: [], error: `The feed answered ${res.status}` };
  const xml = await res.text();
  return isFeed(xml) ? { items: readFeed(xml, url), error: null } : { items: [], error: 'That address isn’t a feed. Look for one ending in /feed or /rss.' };
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  noStore(res);
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
  if (!fromScheduler(req)) return res.status(403).json({ error: 'Not allowed' });
  const srv = srvClient();
  if (!srv) return res.status(503).json({ error: 'Feeds aren’t switched on for this server yet' });
  const readOne = async ({ feed, url }: Due) => {
    const { items, error } = await look(url);
    const made = await srv<number>('social_srv_feed_items', { p_feed: feed, p_items: items, p_error: error, p_url: url }).catch((err) => {
      console.error('Social feed failed:', feed, err?.message || err);
      return 0;
    });
    return { feed, made, error };
  };
  const started = Date.now();
  const done: Awaited<ReturnType<typeof readOne>>[] = [];
  try {
    while (Date.now() - started < TIME_BUDGET_MS) {
      const due = (await srv<Due[]>('social_srv_feeds_due', { p_limit: SIDE_BY_SIDE })) || [];
      if (!due.length) break;
      // Side by side, so one slow site can't hold up the rest
      done.push(...await Promise.all(due.map(readOne)));
    }
    return res.status(200).json({ feeds: done.length, done });
  } catch (err: any) {
    console.error('Social feeds failed:', err?.message || err);
    return res.status(500).json({ error: 'Something went wrong. Please try again.' });
  }
}
