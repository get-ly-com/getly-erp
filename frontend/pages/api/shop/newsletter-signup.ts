import type { NextApiRequest, NextApiResponse } from 'next';
import { createClient } from '@supabase/supabase-js';
import { overLimit } from '@/lib/serverDb';

// POST /api/shop/newsletter-signup { email, name?, tenantId }
// Public (shoppers are not signed in), so it does as little as possible with as little power as possible:
//   * rate limited per caller address, shared across servers
//   * the public key only, never the service-role key; marketing.newsletter_signup checks the shop itself
//   * no email is sent from here: welcome emails go through the shop's own sending setup, so this route
//     can't be used to send Get-ly-branded mail to any address (security review 2026-11-25)

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const EMAIL = /^[^\s@]{1,64}@[^\s@]{1,190}\.[^\s@]{2,}$/;

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Method not allowed' }); }
  if (await overLimit(req, res, 'newsletter-signup', 5, 60)) return;

  const body = typeof req.body === 'string' ? (() => { try { return JSON.parse(req.body); } catch { return {}; } })() : (req.body || {});
  const email = String(body.email || '').trim().toLowerCase();
  const name = body.name ? String(body.name).trim().slice(0, 120) : null;
  const tenant = String(body.tenantId || req.headers['x-tenant-id'] || '').trim();

  if (!EMAIL.test(email) || email.length > 254) return res.status(400).json({ error: 'Invalid email address' });
  if (!UUID.test(tenant)) return res.status(400).json({ error: 'Missing shop' });

  const url = process.env.NEXT_PUBLIC_SUPABASE_URL || '';
  const key = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY || '';
  if (!url || !key) return res.status(503).json({ error: 'Sign-ups aren’t switched on yet' });

  try {
    const db = createClient(url, key, { auth: { persistSession: false } });
    const { data, error } = await db.schema('marketing').rpc('newsletter_signup', { p_tenant_id: tenant, p_email: email, p_name: name });
    if (error) {
      console.error('Newsletter signup RPC error:', error.code, error.message);
      return res.status(error.code === 'PGRST202' ? 503 : 400).json({ error: error.code === 'PGRST202' ? 'Sign-ups aren’t switched on yet' : 'That didn’t work. Please try again.' });
    }
    if ((data as any)?.error) return res.status(400).json({ error: String((data as any).error).slice(0, 200) });
    return res.status(200).json({ success: true });
  } catch (err) {
    console.error('Newsletter signup error:', err);
    return res.status(500).json({ error: 'Something went wrong. Please try again.' });
  }
}
