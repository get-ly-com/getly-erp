import type { NextApiRequest, NextApiResponse } from 'next';
import { createClient } from '@supabase/supabase-js';
import { clientIp, overLimit } from '@/lib/serverDb';

// POST /api/consent { session_id, ga, gtm, meta, tiktok }: records a visitor's cookie choice
// (marketing.set_cookie_consent). The banner keeps the choice in localStorage too, so a database
// problem never fails the visitor.
// Security review 2026-11-25: public key only (never the service-role key), rate limited, the IP and
// browser come from the request itself rather than the body, and there is no GET: a session id alone
// must not reveal anyone's record.

const SESSION = /^[A-Za-z0-9_\-:.]{8,255}$/;

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
  if (await overLimit(req, res, 'cookie-consent', 20, 60)) return;

  const body = typeof req.body === 'string' ? (() => { try { return JSON.parse(req.body); } catch { return {}; } })() : (req.body || {});
  const sessionId = String(body.session_id || '');
  if (!SESSION.test(sessionId)) return res.status(400).json({ error: 'session_id is required' });

  const url = process.env.NEXT_PUBLIC_SUPABASE_URL || '';
  const key = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY || '';
  if (!url || !key) return res.status(200).json({ success: true, message: 'Consent stored locally' });

  try {
    const db = createClient(url, key, { auth: { persistSession: false } });
    const ua = String(req.headers['user-agent'] || 'unknown').slice(0, 500);
    const { data, error } = await db.schema('marketing').rpc('set_cookie_consent', {
      p_session_id: sessionId, p_ga: !!body.ga, p_gtm: !!body.gtm, p_meta: !!body.meta, p_tiktok: !!body.tiktok,
      p_ip_address: (clientIp(req) || 'unknown').slice(0, 45), p_user_agent: ua
    });
    if (error || !(data as { success?: boolean }[] | null)?.[0]?.success) return res.status(200).json({ success: true, message: 'Consent stored locally' });
    return res.status(200).json({ success: true, message: 'Consent recorded', consent_id: (data as any)?.[0]?.consent_id });
  } catch {
    return res.status(200).json({ success: true, message: 'Consent stored locally' });
  }
}
