import type { NextApiRequest, NextApiResponse } from 'next';
import { PROVIDERS, Provider } from '@/lib/connectors';
import { authorizeUrl } from '@/lib/connectorSync';
import { RouteError, appOrigin, call, sendError, signedIn } from '@/lib/serverDb';

// POST /api/intelligence/oauth/start { tenant, provider } -> { url }
// The database makes a one-time state (owners and admins only, never in the demo); the browser
// then goes to the provider to sign in and comes back to /dashboard/integrations/callback.
export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    const { tenant, db } = signedIn(req);
    const provider = String(req.body?.provider || '') as Provider;
    if (!PROVIDERS[provider] || provider === 'stripe') throw new RouteError('Choose QuickBooks, Xero or Shopify');
    const begun = await call<any>(db, 'oauth_begin', { p_tenant: tenant, p_provider: provider });
    res.json({ url: authorizeUrl(provider, { client_id: begun.client_id, shop: begun.shop }, begun.state, appOrigin(req)) });
  } catch (err) {
    sendError(res, err);
  }
}
