import type { NextApiRequest, NextApiResponse } from 'next';
import { clientIp, limitShared, shortHash } from '@/lib/serverDb';
import { serverRpc } from '@/lib/serverRpc';
import { serverKey } from '@/lib/waServer';
import { SITE_KEY, VISITOR_ID, cleanUrl, clip, hostOf } from '@/lib/visitorTracking';

// POST /api/track/<site key>   one page view from frontend/public/embed/t.js (migration 8453)
//   body (text/plain JSON): { v visitor id, u page url, t title, r referrer host, us/um/uc utm tags, dnt }
// Always answers 204 with no body: a beacon never learns whether it was recorded or why not.
// The browser's Origin (or Referer) must be one of the site's allowed domains; the database function checks that
// again together with the site key, on/off and Do Not Track. The caller's IP is only hashed for the rate limit and
// never stored. The database function needs the messaging server key, so this route is the only way in.

export const config = { api: { bodyParser: { sizeLimit: '8kb' } } };

const PER_IP_PER_MINUTE = 120;
const PER_SITE_PER_MINUTE = 6000;

const done = (res: NextApiResponse) => res.status(204).end();

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Access-Control-Allow-Origin', '*');
  res.setHeader('Access-Control-Allow-Methods', 'POST, OPTIONS');
  res.setHeader('Access-Control-Allow-Headers', 'Content-Type');
  res.setHeader('Cache-Control', 'no-store');
  if (req.method === 'OPTIONS') return done(res);
  if (req.method !== 'POST') return res.status(405).end();

  const key = String(req.query.key || '');
  if (!SITE_KEY.test(key)) return done(res);
  const srvKey = serverKey('messaging');
  if (!srvKey) return done(res);

  const originHost = hostOf(req.headers.origin) || hostOf(req.headers.referer);
  if (!originHost) return done(res);

  try {
    await limitShared(`track8453:ip:${shortHash(clientIp(req) || 'unknown')}`, PER_IP_PER_MINUTE, 60);
    await limitShared(`track8453:site:${shortHash(key)}`, PER_SITE_PER_MINUTE, 60);
  } catch {
    return res.status(429).end();
  }

  let body: any = req.body;
  if (typeof body === 'string') { try { body = JSON.parse(body); } catch { body = null; } }
  if (!body || typeof body !== 'object') return done(res);

  const visitor = clip(body.v, 64);
  // The query string is kept here only so the database can keep it when the site turned that on; it drops it otherwise
  const url = cleanUrl(body.u, true);
  if (!VISITOR_ID.test(visitor) || !url || hostOf(url) !== originHost) return done(res);

  await serverRpc('crm_track_hit', {
    p_key: srvKey,
    p_site_key: key,
    p_host: originHost,
    p_visitor: visitor,
    p_url: url,
    p_title: clip(body.t, 300) || null,
    p_referrer_host: clip(body.r, 255).toLowerCase().replace(/[^a-z0-9.-]/g, '') || null,
    p_utm_source: clip(body.us, 100) || null,
    p_utm_medium: clip(body.um, 100) || null,
    p_utm_campaign: clip(body.uc, 150) || null,
    p_dnt: body.dnt === true
  });
  return done(res);
}
