import type { NextApiRequest, NextApiResponse } from 'next';
import { feedCsv, feedItems, feedXml, type FeedShop } from '@/lib/productFeed';
import { appOrigin, overLimit, userClient } from '@/lib/serverDb';

// GET /api/shop/feed/<slug>            -> product feed (Google format XML) for Google Merchant Center, Meta and TikTok
// GET /api/shop/feed/<slug>?format=csv -> the same as CSV
// Public, like the shop itself: it lists only what commerce.shop_info already shows anyone. Channels fetch it on a
// schedule, so it is cached at the edge for 30 minutes.

const SLUG = /^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$/;

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'GET' && req.method !== 'HEAD') { res.setHeader('Allow', 'GET'); return res.status(405).send('Use GET'); }
  if (await overLimit(req, res, 'shop-feed', 30)) return;
  const slug = String(req.query.slug || '').toLowerCase();
  if (!SLUG.test(slug)) return res.status(404).send('Shop not found');
  try {
    const { data, error } = await userClient('').schema('commerce').rpc('shop_info', { p_slug: slug });
    if (error || !data) return res.status(404).send('Shop not found');
    const shop = data as FeedShop;
    if ((data as any).demo) return res.status(404).send('Shop not found');
    const origin = appOrigin(req);
    const items = feedItems(shop, origin);
    res.setHeader('Cache-Control', 'public, s-maxage=1800, stale-while-revalidate=3600');
    res.setHeader('X-Content-Type-Options', 'nosniff');
    if (req.query.format === 'csv') {
      res.setHeader('Content-Type', 'text/csv; charset=utf-8');
      res.setHeader('Content-Disposition', `inline; filename="${slug}-products.csv"`);
      return res.status(200).send(feedCsv(items));
    }
    res.setHeader('Content-Type', 'application/xml; charset=utf-8');
    return res.status(200).send(feedXml(shop, items, origin));
  } catch (err: any) {
    console.error('Product feed failed:', err?.message || err);
    return res.status(500).send('The feed could not be made right now');
  }
}
