import type { NextApiRequest, NextApiResponse } from 'next';
import { FoundAccount, NetError, Network, REDIRECT_PATH, finishSignIn, isNetwork } from '@/lib/socialNetworks';
import { RouteError, appOrigin, sendError, signedIn } from '@/lib/serverDb';

// POST /api/social/oauth/finish { tenant, network, state, code }
// Checks the state, swaps the code for tokens with the app secret, finds the Pages / profiles
// and stores each with its tokens in Vault (social.oauth_complete).
export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    const { tenant, db } = signedIn(req);
    const network = String(req.body?.network || '') as Network;
    const state = String(req.body?.state || '');
    const code = String(req.body?.code || '');
    if (!isNetwork(network)) throw new RouteError('Unknown network');
    if (!state || !code) throw new RouteError('The sign-in didn’t finish. Start connecting again.');
    const social = db.schema('social');
    const app = await social.rpc('oauth_app', { p_tenant: tenant, p_network: network, p_state: state });
    if (app.error) throw new RouteError(app.error.message, 400);

    let found: FoundAccount[];
    try {
      found = await finishSignIn(network, app.data, code, `${appOrigin(req)}${REDIRECT_PATH}`);
    } catch (err) {
      if (err instanceof NetError) throw new RouteError(err.message, 400);
      throw err;
    }
    if (!found.length) {
      const empty: Record<Network, string> = {
        meta: 'No Facebook Pages came back. Make sure you manage a Page and ticked it when Facebook asked.',
        linkedin: 'No LinkedIn Pages came back. You need to be an admin of the Page.',
        x: 'X didn’t return your profile.',
        tiktok: 'TikTok didn’t return your profile.',
        google: 'No YouTube channel came back. Create a channel for this Google account, or choose the right account when Google asks.',
        pinterest: 'No Pinterest boards came back. Create a board first; each board connects as its own account.'
      };
      throw new RouteError(empty[network]);
    }
    const done = await social.rpc('oauth_complete', { p_tenant: tenant, p_network: network, p_state: state, p_accounts: found });
    if (done.error) throw new RouteError(done.error.message, 400);
    res.json({ ok: true, accounts: done.data });
  } catch (err) {
    sendError(res, err);
  }
}
