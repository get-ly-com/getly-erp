import type { NextApiRequest, NextApiResponse } from 'next';
import { NetError } from '@/lib/socialNetworks';
import { connectKey } from '@/lib/socialDispatch';
import { RouteError, limit, sendError, signedIn, subOf } from '@/lib/serverDb';
import { noStore } from '@/lib/serverRpc';
import { serverKey } from '@/lib/waServer';

// POST /api/social/connect-key { tenant, network, fields, account? } -> { account_id, platform, handle }
// Bluesky, Mastodon, Telegram, Discord and Slack: tries the key with the network, then keeps it in
// Vault. The database checks twice that the person is an owner or admin and that it isn't the demo.
const FIELDS = ['handle', 'app_password', 'server', 'token', 'channel', 'webhook', 'name'];
const MAX_FIELD = 500;

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  noStore(res);
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
  try {
    const { tenant, db, token } = signedIn(req);
    limit(`social-connect-key:${subOf(token)}`, 10);
    const network = String(req.body?.network || '');
    const given = req.body?.fields && typeof req.body.fields === 'object' ? req.body.fields : {};
    const fields = Object.fromEntries(FIELDS.filter((k) => typeof given[k] === 'string').map((k) => [k, String(given[k]).slice(0, MAX_FIELD)]));
    const replace = req.body?.account ? String(req.body.account) : null;
    const key = serverKey('automations');
    if (!key) throw new RouteError('Connecting isn’t switched on for this server yet', 503);
    const allowed = await db.schema('social').rpc('key_connect_check', { p_tenant: tenant, p_network: network });
    if (allowed.error?.code === 'PGRST202') throw new RouteError('This part of the app isn’t switched on yet', 501);
    if (allowed.error) throw new RouteError(allowed.error.message, 400);
    const account = await connectKey(network, fields);
    const saved = await db.schema('social').rpc('key_connect', { p_tenant: tenant, p_network: network, p_account: account, p_key: key, p_replace: replace });
    if (saved.error) throw new RouteError(saved.error.message, 400);
    res.json(saved.data);
  } catch (err) {
    sendError(res, err instanceof NetError ? new RouteError(err.message, 400) : err);
  }
}
