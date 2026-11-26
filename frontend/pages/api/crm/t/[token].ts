import type { NextApiRequest, NextApiResponse } from 'next';

// CRM email tracking (migration 872), by each email's own signed token:
//   GET /api/crm/t/<token>?o=1   the open pixel: always a 1x1 GIF, whatever the token
//   GET /api/crm/t/<token>?l=2   link 2 of the email: counted, then sent on to the address in the email
// The token is the email id plus an HMAC the database checks, so it can't be guessed. Nothing about the
// email is ever shown here; a bad token gets the same pixel or the same "expired" page.
// Counting respects the company's tracking switch (CRM settings, Email); links keep working either way.

const TOKEN = /^[0-9a-f]{64}$/;
const PIXEL = Buffer.from('R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7', 'base64');
const BASE = (process.env.NEXT_PUBLIC_SUPABASE_URL || '').replace(/\/+$/, '');
const KEY = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY || '';

// The anon key only reaches crm.email_track_open / crm.email_track_click, which check the token themselves
async function crmRpc(name: string, args: Record<string, unknown>): Promise<any> {
  if (!BASE || !KEY) return null;
  try {
    const response = await fetch(`${BASE}/rest/v1/rpc/${name}`, {
      method: 'POST',
      headers: {
        apikey: KEY, Authorization: `Bearer ${KEY}`, 'Content-Type': 'application/json',
        'Content-Profile': 'crm', 'Accept-Profile': 'crm', Accept: 'application/json'
      },
      body: JSON.stringify(args),
      signal: AbortSignal.timeout(8000)
    });
    if (!response.ok) return null;
    const text = await response.text();
    return text ? JSON.parse(text) : null;
  } catch {
    return null;
  }
}

const expired = (res: NextApiResponse) => {
  res.status(404).setHeader('Content-Type', 'text/html; charset=utf-8');
  res.send('<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="robots" content="noindex"><title>This link has expired</title>'
    + '<style>body{margin:0;min-height:100vh;display:grid;place-items:center;padding:24px;background:#f7f7f9;color:#17171c;font:15px/1.5 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,Arial,sans-serif}'
    + '.c{background:#fff;border:1px solid #e6e6eb;border-radius:16px;padding:28px;max-width:420px;text-align:center}h1{font-size:20px;margin:0 0 8px}p{color:#6b6b7a;margin:0}'
    + '@media (prefers-color-scheme:dark){body{background:#0f0f13;color:#ececf1}.c{background:#16161c;border-color:#272730}p{color:#9494a4}}</style></head>'
    + '<body><div class="c"><h1>This link has expired</h1><p>The email it came from may be old. You can close this page.</p></div></body></html>');
};

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  const token = typeof req.query.token === 'string' ? req.query.token.toLowerCase() : '';
  res.setHeader('Cache-Control', 'no-store, max-age=0');
  res.setHeader('Referrer-Policy', 'no-referrer');
  res.setHeader('X-Robots-Tag', 'noindex');

  if (req.method !== 'GET' && req.method !== 'HEAD') {
    res.setHeader('Allow', 'GET, HEAD');
    return res.status(405).end();
  }

  if (req.query.o !== undefined) {
    // HEAD is a prefetch or a check, not an open
    if (req.method === 'GET' && TOKEN.test(token)) await crmRpc('email_track_open', { p_token: token });
    res.status(200).setHeader('Content-Type', 'image/gif');
    return res.send(PIXEL);
  }

  const link = Number(req.query.l);
  if (!TOKEN.test(token) || !Number.isInteger(link) || link < 0 || link > 49) return expired(res);
  const url = await crmRpc('email_track_click', { p_token: token, p_link: link });
  // Only ever onward to a plain web address that was in the email
  if (typeof url !== 'string' || !/^https?:\/\/[^\s<>"]+$/i.test(url)) return expired(res);
  res.redirect(302, url);
}
