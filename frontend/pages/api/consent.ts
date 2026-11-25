import type { NextApiRequest, NextApiResponse } from 'next';

// /api/consent: cookie consent from the banner (components/CookieConsent.tsx).
//   POST { session_id, ga, gtm, meta, tiktok }  records the choice (public.set_cookie_consent)
//   GET  ?session_id=...                          reads it back (public.get_cookie_consent)
// The banner keeps the choice in localStorage too, so a database problem never fails the visitor.

type ConsentBody = {
  session_id?: string; ga?: boolean; gtm?: boolean; meta?: boolean; tiktok?: boolean;
  ip_address?: string; user_agent?: string;
};

const header = (req: NextApiRequest, name: string) => {
  const v = req.headers[name];
  return Array.isArray(v) ? v[0] : v || '';
};

async function callRpc(name: string, args: Record<string, unknown>) {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const key = process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!url || !key) return null;
  return fetch(`${url}/rest/v1/rpc/${name}`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', apikey: key, Authorization: `Bearer ${key}` },
    body: JSON.stringify(args),
    signal: AbortSignal.timeout(10000)
  });
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');

  if (req.method === 'POST') {
    try {
      const body: ConsentBody = typeof req.body === 'string' ? JSON.parse(req.body || '{}') : (req.body || {});
      if (!body.session_id) return res.status(400).json({ error: 'session_id is required' });
      const ip = body.ip_address || header(req, 'x-forwarded-for').split(',')[0].trim() || header(req, 'x-real-ip') || header(req, 'cf-connecting-ip') || 'unknown';
      const agent = body.user_agent || header(req, 'user-agent') || 'unknown';
      const response = await callRpc('set_cookie_consent', {
        p_session_id: body.session_id, p_ga: !!body.ga, p_gtm: !!body.gtm, p_meta: !!body.meta, p_tiktok: !!body.tiktok,
        p_ip_address: ip, p_user_agent: agent
      });
      if (!response) return res.status(200).json({ success: true, message: 'Consent stored locally' });
      if (!response.ok) {
        console.error('Cookie consent RPC error:', await response.text().catch(() => ''));
        return res.status(200).json({ success: true, message: 'Consent stored locally (database unavailable)' });
      }
      const data: any = await response.json().catch(() => null);
      return res.status(200).json({ success: true, message: 'Consent recorded successfully', consent_id: data?.[0]?.consent_id });
    } catch (err) {
      console.error('Error processing consent:', err);
      return res.status(200).json({ success: true, message: 'Consent stored locally' });
    }
  }

  if (req.method === 'GET') {
    try {
      const sessionId = String(req.query.session_id || '');
      if (!sessionId) return res.status(400).json({ error: 'session_id query parameter is required' });
      const response = await callRpc('get_cookie_consent', { p_session_id: sessionId });
      if (!response) return res.status(500).json({ error: 'Supabase not configured' });
      if (!response.ok) return res.status(response.status).json({ error: 'Failed to retrieve consent' });
      const data: any = await response.json().catch(() => null);
      if (!data || data.length === 0) return res.status(200).json({ found: false, message: 'No consent record found' });
      return res.status(200).json({ found: true, consent: data[0] });
    } catch (err) {
      console.error('Error retrieving consent:', err);
      return res.status(500).json({ error: 'Internal server error' });
    }
  }

  res.setHeader('Allow', 'GET, POST');
  return res.status(405).json({ error: 'Use GET or POST' });
}
