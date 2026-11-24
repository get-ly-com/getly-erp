import type { NextApiRequest, NextApiResponse } from 'next';
import { noStore, sameOrigin, serverRpc } from '@/lib/serverRpc';

// Asks for a one-time sign-in link. The answer is the same whether or not the email has access.
export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  noStore(res);
  if (req.method !== 'POST') {
    res.setHeader('Allow', 'POST');
    return res.status(405).end();
  }
  if (!sameOrigin(req)) return res.status(403).json({ error: 'Not allowed' });
  const key = typeof req.body?.key === 'string' ? req.body.key.slice(0, 64) : '';
  const email = typeof req.body?.email === 'string' ? req.body.email.slice(0, 254) : '';
  const result = await serverRpc('portal_request_link', { p_key: key, p_email: email });
  if (!result.ok) return res.status(result.status).json({ error: result.error });
  return res.status(200).json(result.data);
}
