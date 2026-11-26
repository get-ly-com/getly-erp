import type { NextApiRequest, NextApiResponse } from 'next';
import { noStore, portalSession, sameOrigin, serverRpc, setPortalCookie } from '@/lib/serverRpc';

// POST { token }  turns a one-time link into a session, kept in an httpOnly cookie
// GET             who is signed in
// DELETE          signs out
const TOKEN = /^[0-9a-f]{64}$/;

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  noStore(res);
  if (req.method === 'POST') {
    if (!sameOrigin(req)) return res.status(403).json({ error: 'Not allowed' });
    const token = typeof req.body?.token === 'string' ? req.body.token : '';
    if (!TOKEN.test(token)) return res.status(400).json({ error: 'This sign-in link is not valid. Ask for a new one.' });
    const result = await serverRpc<{ session: string; expires_at: string; preview: boolean; key: string }>('portal_verify', { p_token: token });
    if (!result.ok) return res.status(result.status).json({ error: result.error });
    const seconds = (new Date(result.data.expires_at).getTime() - Date.now()) / 1000;
    setPortalCookie(res, result.data.session, seconds);
    return res.status(200).json({ preview: result.data.preview, key: result.data.key });
  }

  const session = portalSession(req);
  if (req.method === 'DELETE') {
    if (!sameOrigin(req)) return res.status(403).json({ error: 'Not allowed' });
    if (session) await serverRpc('portal_logout', { p_session: session });
    setPortalCookie(res, '', 0);
    return res.status(200).json({ ok: true });
  }

  if (req.method === 'GET') {
    if (!session) return res.status(401).json({ error: 'Please sign in again' });
    const result = await serverRpc('portal_me', { p_session: session });
    if (!result.ok) {
      if (result.status === 401) setPortalCookie(res, '', 0);
      return res.status(result.status).json({ error: result.error });
    }
    return res.status(200).json(result.data);
  }

  res.setHeader('Allow', 'GET, POST, DELETE');
  return res.status(405).end();
}
