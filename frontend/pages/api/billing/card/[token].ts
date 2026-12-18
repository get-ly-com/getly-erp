import type { NextApiRequest, NextApiResponse } from 'next';
import type { SupabaseClient } from '@supabase/supabase-js';
import { randomBytes } from 'crypto';
import { cardSaverFor } from '@/lib/savedCards';
import { serviceKey } from '@/lib/serverKeys';
import { RouteError, appOrigin, clientIp, limitShared, sendError, shortHash, userClient } from '@/lib/serverDb';

// Save a card for subscription payments, from the customer's subscription page (migration 6970).
//   GET  /api/billing/card/:token                  -> may this subscription save a card, and is one saved (no secrets)
//   POST /api/billing/card/:token                  -> opens the company's own gateway's card page, returns { url }
//   GET  /api/billing/card/:token?session=cs_|gs_  -> after the gateway sends the customer back: checks with the gateway and saves the card
//   DELETE /api/billing/card/:token                -> removes the saved card
// :token is the subscription's portal token. The gateway key comes from the company's own connector (Vault)
// and only moves between this server, the database (with the server key) and the gateway.

const TOKEN = /^[0-9a-f]{64}$/;

// The payments service key (lib/serverKeys): the only key the card functions accept
const serverKey = () => {
  const key = serviceKey('payments');
  if (!key) throw new RouteError('Online payments aren’t switched on for this server yet', 503);
  return key;
};

async function rpc<T = any>(db: SupabaseClient, name: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await db.rpc(name, args);
  if (error) {
    const off = error.code === '42501';
    throw new RouteError(off ? 'Online payments aren’t switched on for this server yet' : (error.code === 'P0001' && error.message ? error.message : 'That didn’t work. Please try again.'), off ? 503 : 400);
  }
  return data as T;
}

const ipOf = (req: NextApiRequest) => clientIp(req) || 'unknown';
const guard = async (req: NextApiRequest, token: string, what: string, perMinute: number) => {
  await limitShared(`subcard:${what}:ip:${ipOf(req)}`, perMinute, 60);
  await limitShared(`subcard:${what}:link:${shortHash(token)}`, perMinute * 3, 60);
};

async function finish(req: NextApiRequest, db: SupabaseClient, token: string, session: string) {
  const key = serverKey();
  const setup = await rpc<any>(db, 'subcard_setup', { p_key: key, p_token: token, p_session: session });
  if (setup.completed) return rpc(db, 'subcard_info', { p_token: token });
  const saver = cardSaverFor(setup.provider);
  if (!saver || setup.gateway?.provider !== setup.provider || setup.gateway?.mode !== setup.mode) {
    throw new RouteError('This company changed its payment gateway, so the card can’t be saved. Please try again.');
  }
  const query: Record<string, string> = {};
  for (const [k, v] of Object.entries(req.query)) if (typeof v === 'string' && k !== 'token') query[k] = v.slice(0, 200);
  const card = await saver.finish(setup.gateway, { session, provider_ref: setup.provider_ref || null, customer_ref: setup.customer_ref, query });
  if (!card) throw new RouteError('The card wasn’t saved. Please try again.');
  return rpc(db, 'subcard_done', {
    p_key: key, p_token: token, p_session: session, p_method: card.method,
    p_brand: card.brand, p_last4: card.last4, p_exp_month: card.exp_month, p_exp_year: card.exp_year, p_agreement: card.agreement
  });
}

async function start(req: NextApiRequest, db: SupabaseClient, token: string) {
  const key = serverKey();
  if (req.body?.agree !== true) throw new RouteError('Tick the box to agree before saving your card');
  const c = await rpc<any>(db, 'subcard_context', { p_key: key, p_token: token });
  const saver = cardSaverFor(c.gateway?.provider);
  if (!saver) throw new RouteError('Saving a card isn’t available for this subscription');
  const origin = appOrigin(req);
  // bank debits the company offers in this subscription's currency (Stripe only, migration 6972)
  const methods = c.gateway?.provider === 'stripe' ? await rpc<string[]>(db, 'subcard_methods', { p_token: token }).catch(() => []) : [];
  const setupId = `gs_${randomBytes(16).toString('hex')}`;
  const started = await saver.start(c.gateway, {
    customer_ref: c.customer_ref, contact_id: c.customer_id, name: c.customer_name, email: c.customer_email, phone: c.customer_phone,
    consent: c.consent, setup_id: setupId,
    return_url: `${origin}/billing/${token}?session=${setupId}`,   // Stripe swaps in its own {CHECKOUT_SESSION_ID}
    cancel_url: `${origin}/billing/${token}`,
    booking: c.subscription_id, currency: c.currency, company: c.company,
    purpose: 'Card saved for subscription payments', methods: methods || []
  });
  await rpc(db, 'subcard_started', {
    p_key: key, p_token: token, p_session: started.session, p_customer: started.customer, p_ip: ipOf(req), p_provider_ref: started.provider_ref
  });
  return { url: started.url };
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  const token = String(req.query.token || '');
  try {
    if (!TOKEN.test(token)) throw new RouteError('Subscription not found', 404);
    const db = userClient('');

    if (req.method === 'GET' && typeof req.query.session === 'string') {
      await guard(req, token, 'done', 20);
      return res.status(200).json(await finish(req, db, token, req.query.session));
    }
    if (req.method === 'GET') {
      await guard(req, token, 'get', 60);
      const info = await rpc(db, 'subcard_info', { p_token: token });
      if (!info) throw new RouteError('Subscription not found', 404);
      return res.status(200).json(info);
    }
    if (req.method === 'POST') {
      await guard(req, token, 'post', 6);
      return res.status(201).json(await start(req, db, token));
    }
    if (req.method === 'DELETE') {
      await guard(req, token, 'remove', 6);
      return res.status(200).json(await rpc(db, 'subcard_remove', { p_token: token }));
    }
    res.setHeader('Allow', 'GET, POST, DELETE');
    return res.status(405).json({ error: 'Use GET, POST or DELETE' });
  } catch (err) {
    sendError(res, err);
  }
}
