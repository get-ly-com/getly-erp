import type { NextApiRequest, NextApiResponse } from 'next';
import { sameOrigin, serverRpc } from '@/lib/serverRpc';

// POST /api/affiliate/attach  { slug, number, email }
// Called by the storefront right after checkout (before any redirect to the pay page). If the buyer came through an
// affiliate link, the gly_aff cookie ties this order to that link (marketing.affiliate_attach, migration 876).
// Always answers 200 { ok } so nothing about orders can be learned from it.

const TOKEN = /^[0-9a-f]{32}$/;
const SLUG = /^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$/;

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') return res.status(405).end();
  if (!sameOrigin(req)) return res.status(403).json({ ok: false });

  const token = req.cookies?.gly_aff || '';
  let body: any = req.body;
  if (typeof body === 'string') { try { body = JSON.parse(body); } catch { body = null; } }
  const slug = typeof body?.slug === 'string' ? body.slug.toLowerCase() : '';
  const number = Number(body?.number);
  const email = typeof body?.email === 'string' ? body.email.trim().slice(0, 254) : '';
  if (!TOKEN.test(token) || !SLUG.test(slug) || !Number.isInteger(number) || number <= 0 || !email) {
    return res.status(200).json({ ok: false });
  }
  const result = await serverRpc<any>('affiliate_attach', { p_token: token, p_slug: slug, p_number: number, p_email: email });
  return res.status(200).json({ ok: !!(result.ok && result.data?.ok) });
}
