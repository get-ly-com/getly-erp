import type { NextApiRequest, NextApiResponse } from 'next';
import { appOrigin } from '@/lib/serverDb';

// Some gateways (PayTabs) send the customer back with a POST. Turn that into a normal page visit.
// Only our own /pay/<token> pages are allowed as the destination.
export default function handler(req: NextApiRequest, res: NextApiResponse) {
  const origin = appOrigin(req);
  const to = String(req.query.to || '');
  let target = `${origin}/`;
  try {
    const url = new URL(to);
    if (url.origin === origin && /^\/pay\/[0-9a-f]{64}$/.test(url.pathname)) target = `${origin}${url.pathname}?paid=1`;
  } catch { /* fall back to home */ }
  res.setHeader('Cache-Control', 'no-store');
  res.redirect(303, target);
}
