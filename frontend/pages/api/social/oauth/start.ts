import type { NextApiRequest, NextApiResponse } from 'next';
import { Network, REDIRECT_PATH, authorizeUrl } from '@/lib/socialNetworks';
import { RouteError, appOrigin, sendError, signedIn } from '@/lib/serverDb';

// POST /api/social/oauth/start { tenant, network } -> { url }
// The database makes a one-time state (owners and admins only, never in the demo) and, for X,
// the PKCE challenge. The browser then signs in on the network and comes back to
// /dashboard/social/connected, which calls /api/social/oauth/finish.
export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    const { tenant, db } = signedIn(req);
    const network = String(req.body?.network || '') as Network;
    if (!['meta', 'linkedin', 'x'].includes(network)) throw new RouteError('Choose Facebook and Instagram, LinkedIn or X');
    const { data, error } = await db.schema('social').rpc('oauth_begin', { p_tenant: tenant, p_network: network });
    if (error) throw new RouteError(error.message, error.code === '42501' ? 403 : 400);
    const redirect = `${appOrigin(req)}${REDIRECT_PATH}`;
    res.json({ url: authorizeUrl(network, { client_id: data.client_id, code_challenge: data.code_challenge }, `${network}.${data.state}`, redirect) });
  } catch (err) {
    sendError(res, err);
  }
}
