import type { NextApiRequest, NextApiResponse } from 'next';
import { serverRpc } from '@/lib/serverRpc';

// Refer a friend share link: GET /api/r/<code>
// Counts the visit (marketing.referral_visit, migration 876) and sends the friend to the shop. The code is kept in
// the gly_ref cookie for 30 days (readable by the storefront so it can fill the discount box). The friend's discount
// itself is an ordinary discount code, checked at checkout.

const CODE = /^[A-Za-z0-9][A-Za-z0-9_-]{1,31}$/;

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store, max-age=0');
  res.setHeader('Referrer-Policy', 'no-referrer');
  res.setHeader('X-Robots-Tag', 'noindex');
  if (req.method !== 'GET' && req.method !== 'HEAD') return res.status(405).end();

  const code = typeof req.query.code === 'string' ? req.query.code.toUpperCase() : '';
  if (!CODE.test(code)) return res.redirect(302, '/');
  const result = await serverRpc<any>('referral_visit', { p_code: code });
  if (!result.ok || !result.data?.ok) return res.redirect(302, '/');

  const secure = process.env.NODE_ENV === 'production' ? '; Secure' : '';
  res.setHeader('Set-Cookie', `gly_ref=${encodeURIComponent(result.data.code)}; Path=/; SameSite=Lax; Max-Age=${30 * 86400}${secure}`);
  const slug = typeof result.data.slug === 'string' && /^[a-z0-9-]{3,40}$/.test(result.data.slug) ? result.data.slug : '';
  return res.redirect(302, slug ? `/shop/${slug}?ref=${encodeURIComponent(result.data.code)}` : '/');
}
