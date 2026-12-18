import type { NextApiRequest, NextApiResponse } from 'next';
import { providerFetch } from '@/lib/payAdapters';
import { RouteError, appOrigin, overLimit, sendError, userClient } from '@/lib/serverDb';
import { serviceKey } from '@/lib/serverKeys';

// POST /api/shop/wallet { slug }  (migration 6978)
// Apple Pay only shows on web addresses registered on the merchant's own Stripe account. Before the shop
// shows its wallet button, this registers the address the shopper is on: the app's own address, or one of
// the shop's live custom domains (never a host the caller makes up). Stripe keeps the registration, so this
// runs at most once per address per server instance. Returns nothing secret.

const SLUG = /^[a-z0-9][a-z0-9-]{1,62}$/;
const done = new Set<string>();

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  try {
    if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
    if (await overLimit(req, res, 'shop-wallet', 20)) return;
    const slug = String(req.body?.slug || '');
    if (!SLUG.test(slug)) throw new RouteError('Shop not found', 404);
    const key = serviceKey('payments');
    if (!key) return res.status(200).json({ ok: false });

    const { data: g, error } = await userClient('').rpc('shop_wallet_gateway', { p_key: key, p_slug: slug });
    if (error || !g?.secret) return res.status(200).json({ ok: false });

    const host = String(req.headers['x-forwarded-host'] || req.headers.host || '').toLowerCase().split(':')[0];
    const appHost = new URL(appOrigin(req)).hostname.toLowerCase();
    const allowed = host === appHost || (Array.isArray(g.domains) && g.domains.includes(host));
    if (!allowed || host === 'localhost' || /^\d+\.\d+\.\d+\.\d+$/.test(host)) return res.status(200).json({ ok: false });

    const memo = `${g.tenant_id}:${g.mode}:${host}`;
    if (!done.has(memo)) {
      const r = await providerFetch('https://api.stripe.com/v1/payment_method_domains', {
        method: 'POST',
        headers: { Authorization: `Bearer ${g.secret}`, 'Content-Type': 'application/x-www-form-urlencoded' },
        body: new URLSearchParams({ domain_name: host, enabled: 'true' })
      });
      // Already registered comes back as an error from Stripe; either way the address is on the account
      if (r.ok || /already/i.test(String(r.json?.error?.message || ''))) done.add(memo);
      else console.error('Stripe wallet domain registration failed:', r.status, r.json?.error?.code || '');
    }
    return res.status(200).json({ ok: done.has(memo) });
  } catch (err) {
    sendError(res, err);
  }
}
