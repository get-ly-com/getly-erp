import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, sendError, tokenOf } from '@/lib/serverDb';
import { SCORM_COOKIE } from '@/lib/scorm';
import { sameOrigin } from '@/lib/serverRpc';

// POST /api/scorm/session  (Authorization: Bearer <access token>)
// A course in a frame loads its own pages, scripts and images, and those requests can't carry the
// sign-in header. The launch page calls this first: it puts the person's current sign-in in an
// httpOnly cookie that is only sent to /api/scorm, so files are read from storage as that person.
// The cookie ends when the sign-in does.

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    if (!sameOrigin(req)) throw new RouteError('Open the course from Get-ly', 403);
    const token = tokenOf(req);
    if (!token) throw new RouteError('Sign in first', 401);
    let exp = 0;
    try { exp = Number(JSON.parse(Buffer.from(token.split('.')[1], 'base64url').toString()).exp) || 0; } catch { exp = 0; }
    const maxAge = Math.min(3600, Math.max(0, exp - Math.floor(Date.now() / 1000)));
    if (!maxAge) throw new RouteError('Sign in again', 401);
    const secure = process.env.NODE_ENV === 'production' ? '; Secure' : '';
    res.setHeader('Set-Cookie', `${SCORM_COOKIE}=${token}; Path=/api/scorm; HttpOnly; SameSite=Strict; Max-Age=${maxAge}${secure}`);
    res.setHeader('Cache-Control', 'no-store');
    res.status(200).json({ ok: true, expires_in: maxAge });
  } catch (err) {
    sendError(res, err);
  }
}
