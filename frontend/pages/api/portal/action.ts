import type { NextApiRequest, NextApiResponse } from 'next';
import { noStore, portalSession, sameOrigin, serverRpc } from '@/lib/serverRpc';

// Changes a portal user can make: raise a support request, or (suppliers) update their details
export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  noStore(res);
  if (req.method !== 'POST') {
    res.setHeader('Allow', 'POST');
    return res.status(405).end();
  }
  if (!sameOrigin(req)) return res.status(403).json({ error: 'Not allowed' });
  const session = portalSession(req);
  if (!session) return res.status(401).json({ error: 'Please sign in again' });
  const body = req.body || {};
  const text = (value: unknown, max: number) => (typeof value === 'string' ? value.slice(0, max) : '');

  let result;
  if (body.action === 'ticket') {
    result = await serverRpc('portal_raise_ticket', { p_session: session, p_subject: text(body.subject, 200), p_description: text(body.description, 4000) });
  } else if (body.action === 'vendor') {
    result = await serverRpc('portal_update_vendor', {
      p_session: session,
      p_data: { email: text(body.email, 254), phone: text(body.phone, 40), address: text(body.address, 500) }
    });
  } else {
    return res.status(400).json({ error: 'Unknown action' });
  }
  if (!result.ok) return res.status(result.status).json({ error: result.error });
  return res.status(200).json(result.data ?? { ok: true });
}
