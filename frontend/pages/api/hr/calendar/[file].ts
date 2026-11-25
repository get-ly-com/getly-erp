import type { NextApiRequest, NextApiResponse } from 'next';

// GET /api/hr/calendar/<token>.ics
// A person's private team calendar feed, for Google, Outlook or Apple Calendar. Calendar apps cannot sign in, so the
// 256-bit secret in the link is the key. public.hr_calendar_ics checks it against a stored SHA-256 hash, checks the
// person is still employed, still a member and not blocked by Access, and returns only what that person may see
// (colleagues' leave as "Off"). Anything wrong gives the same 404, so the route says nothing about who exists.

const TOKEN = /^[0-9a-f]{64}$/;
const BASE = (process.env.NEXT_PUBLIC_SUPABASE_URL || '').replace(/\/+$/, '');
const KEY = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY || '';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Referrer-Policy', 'no-referrer');
  res.setHeader('X-Robots-Tag', 'noindex');
  if (req.method !== 'GET' && req.method !== 'HEAD') {
    res.setHeader('Allow', 'GET, HEAD');
    return res.status(405).send('Use GET');
  }
  const file = typeof req.query.file === 'string' ? req.query.file : '';
  const token = file.replace(/\.ics$/, '');
  const notFound = () => { res.setHeader('Cache-Control', 'no-store'); return res.status(404).send('Calendar not found'); };
  if (!TOKEN.test(token)) return notFound();
  if (!BASE || !KEY) { res.setHeader('Cache-Control', 'no-store'); return res.status(503).send('This part of the app isn’t set up yet'); }

  try {
    const response = await fetch(`${BASE}/rest/v1/rpc/hr_calendar_ics`, {
      method: 'POST',
      headers: { apikey: KEY, Authorization: `Bearer ${KEY}`, 'Content-Type': 'application/json', Accept: 'application/json' },
      body: JSON.stringify({ p_token: token }),
      signal: AbortSignal.timeout(15000)
    });
    if (!response.ok) return notFound();
    const body = await response.json().catch(() => null);
    if (typeof body !== 'string' || !body.startsWith('BEGIN:VCALENDAR')) return notFound();
    res.setHeader('Content-Type', 'text/calendar; charset=utf-8');
    res.setHeader('Content-Disposition', 'inline; filename="team-calendar.ics"');
    res.setHeader('Cache-Control', 'private, max-age=300');
    return res.status(200).send(body);
  } catch {
    res.setHeader('Cache-Control', 'no-store');
    return res.status(502).send('We couldn’t reach the server. Please try again.');
  }
}
