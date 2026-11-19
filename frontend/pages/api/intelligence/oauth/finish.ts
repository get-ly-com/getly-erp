import { createHmac, timingSafeEqual } from 'crypto';
import type { NextApiRequest, NextApiResponse } from 'next';
import { Provider } from '@/lib/connectors';
import { exchangeCode, qboCompanyName, registerShopifyHooks, xeroTenant } from '@/lib/connectorSync';
import { RouteError, appOrigin, call, sendError, signedIn } from '@/lib/serverDb';

// POST /api/intelligence/oauth/finish { tenant, provider, state, code, realmId?, query? }
// Checks the state, swaps the code for tokens with the company's own app secret, stores the
// tokens in Vault (planning.oauth_complete) and, for Shopify, registers the webhooks.

const safeEqual = (a: string, b: string) => {
  const x = Buffer.from(a);
  const y = Buffer.from(b);
  return x.length === y.length && timingSafeEqual(x, y);
};

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    const { tenant, db } = signedIn(req);
    const provider = String(req.body?.provider || '') as Provider;
    const state = String(req.body?.state || '');
    const code = String(req.body?.code || '');
    if (!['quickbooks', 'xero', 'shopify'].includes(provider)) throw new RouteError('Unknown connector');
    if (!state || !code) throw new RouteError('The sign-in didn’t finish. Start connecting again.');

    const app = await call<any>(db, 'oauth_app', { p_tenant: tenant, p_provider: provider, p_state: state });
    const origin = appOrigin(req);

    if (provider === 'shopify') {
      // Shopify signs the callback with the app secret; anything else is refused
      const query = (req.body?.query || {}) as Record<string, string>;
      const message = Object.keys(query).filter((k) => k !== 'hmac' && k !== 'signature').sort().map((k) => `${k}=${query[k]}`).join('&');
      const digest = createHmac('sha256', app.client_secret).update(message).digest('hex');
      if (!query.hmac || !safeEqual(digest, String(query.hmac))) throw new RouteError('Shopify’s signature didn’t match. Start connecting again.', 400);
      if (String(query.shop || '').toLowerCase() !== app.shop) throw new RouteError('That was a different shop from the one you set up.', 400);
    }

    const tokens = await exchangeCode(provider, app, code, origin);
    let externalId = '';
    let name = '';
    let expires: string | null = null;
    if (provider === 'quickbooks') {
      externalId = String(req.body?.realmId || '');
      if (!/^\d{1,30}$/.test(externalId)) throw new RouteError('QuickBooks didn’t say which company to use. Connect again.');
      name = (await qboCompanyName(tokens.access_token, externalId)) || `QuickBooks company ${externalId}`;
      expires = new Date(Date.now() + Number(tokens.expires_in || 3600) * 1000).toISOString();
    } else if (provider === 'xero') {
      const org = await xeroTenant(tokens.access_token);
      externalId = org.id; name = org.name;
      expires = new Date(Date.now() + Number(tokens.expires_in || 1800) * 1000).toISOString();
    } else {
      externalId = app.shop; name = app.shop;
    }
    await call(db, 'oauth_complete', {
      p_tenant: tenant, p_provider: provider, p_state: state, p_tokens: tokens, p_external_id: externalId, p_account_name: name, p_expires_at: expires
    });

    let hooks: string[] = [];
    if (provider === 'shopify') {
      let customersUrl: string | null = null;
      const gateway = (process.env.NEXT_PUBLIC_API_BASE_URL || '').replace(/\/+$/, '');
      const inbound = await db.schema('integrations').rpc('save_inbound', { p_tenant: tenant, p_hook: null, p_name: 'Shopify customers', p_source: 'Shopify' });
      if (!inbound.error && inbound.data?.token && gateway) customersUrl = `${gateway}/api/hooks/in/${inbound.data.token}`;
      hooks = await registerShopifyHooks(app.shop, tokens.access_token, `${origin}/api/intelligence/hooks/shopify?c=${app.connection_id}`, customersUrl);
    }
    await call(db, 'connector_result', { p_tenant: tenant, p_provider: provider, p_ok: true, p_error: null, p_result: { connected: name, webhooks: hooks } });
    res.json({ ok: true, name, webhooks: hooks });
  } catch (err) {
    sendError(res, err);
  }
}
