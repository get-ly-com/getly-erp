import { createHash } from 'crypto';
import type { NextApiRequest, NextApiResponse } from 'next';
import { serverRpc } from '@/lib/serverRpc';

// Affiliate link: GET /api/a/<code>
// Records the click (marketing.affiliate_click, migration 876), sets the attribution cookie for the company's
// cookie days and sends the visitor on to the link's page. Last click wins. The visitor's IP is only kept as a
// salted hash, used to count the same person once and to stop click flooding.

const AFFILIATE_COOKIE = 'gly_aff';
const CODE = /^[a-z0-9][a-z0-9-]{2,39}$/;

const ipHash = (req: NextApiRequest) => {
  const fwd = String(req.headers['x-forwarded-for'] || '').split(',')[0].trim();
  const ip = fwd || req.socket?.remoteAddress || '';
  if (!ip) return null;
  const salt = process.env.AFFILIATE_SALT || process.env.NEXT_PUBLIC_SUPABASE_URL || 'getly';
  return createHash('sha256').update(`${salt}|${ip}`).digest('hex').slice(0, 40);
};

// Only our own paths or a full https address, never protocol-relative tricks
const safeDestination = (value: unknown) => {
  const dest = typeof value === 'string' ? value : '';
  if (dest === '/' || /^\/[^/\\]/.test(dest)) return dest;
  if (/^https:\/\/[^\s/]+\.[^\s]+$/i.test(dest)) return dest;
  return '/';
};

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store, max-age=0');
  res.setHeader('Referrer-Policy', 'no-referrer');
  res.setHeader('X-Robots-Tag', 'noindex');
  if (req.method !== 'GET' && req.method !== 'HEAD') return res.status(405).end();

  const code = typeof req.query.code === 'string' ? req.query.code.toLowerCase() : '';
  if (!CODE.test(code)) return res.redirect(302, '/');

  const result = await serverRpc<any>('affiliate_click', {
    p_code: code,
    p_ip_hash: ipHash(req),
    p_user_agent: String(req.headers['user-agent'] || '').slice(0, 200) || null,
    p_referrer: String(req.headers.referer || '').slice(0, 300) || null
  });
  if (!result.ok || !result.data?.ok) return res.redirect(302, '/');

  const token = typeof result.data.token === 'string' && /^[0-9a-f]{32}$/.test(result.data.token) ? result.data.token : '';
  if (token) {
    const days = Math.min(365, Math.max(1, Number(result.data.days) || 30));
    const secure = process.env.NODE_ENV === 'production' ? '; Secure' : '';
    res.setHeader('Set-Cookie', `${AFFILIATE_COOKIE}=${token}; Path=/; HttpOnly; SameSite=Lax; Max-Age=${days * 86400}${secure}`);
  }
  return res.redirect(302, safeDestination(result.data.destination));
}
