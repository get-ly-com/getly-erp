import type { NextApiRequest, NextApiResponse } from 'next';
import type { SupabaseClient } from '@supabase/supabase-js';
import { randomBytes } from 'crypto';
import { cardSaverFor } from '@/lib/savedCards';
import { RouteError, appOrigin, clientIp, limitShared, sendError, shortHash, userClient } from '@/lib/serverDb';

// Save a card for no-show and late-cancel fees, from the public booking pages (migrations 981 and 1040).
//   GET  /api/savecard/:token                  -> may this booking save a card, and is one saved (no secrets)
//   POST /api/savecard/:token                  -> opens the company's gateway's own card page, returns { url }
//   GET  /api/savecard/:token?session=cs_|gs_  -> after the gateway sends the customer back: checks the setup with the gateway and saves the card
// :token is the booking's manage token. Gateway keys and card ids only move between the server, the database
// (with the server key) and the gateway. Adapters per gateway live in lib/savedCards.ts and lib/cardSavers.

const TOKEN = /^[0-9a-f]{64}$/;

const serverKey = () => {
  const key = process.env.EINVOICE_SERVER_KEY || '';
  if (key.length < 32) throw new RouteError('Online payments aren’t switched on for this server yet', 503);
  return key;
};

async function rpc<T = any>(db: SupabaseClient, name: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await db.rpc(name, args);
  if (error) throw new RouteError(error.code === '42501' ? 'Online payments aren’t switched on for this server yet' : (error.code === 'P0001' && error.message ? error.message : 'That didn’t work. Please try again.'), error.code === '42501' ? 503 : 400);
  return data as T;
}

const ipOf = (req: NextApiRequest) => clientIp(req) || 'unknown';
// One limit per caller and one per link, shared by every server instance; the bucket never holds the token itself
const guard = async (req: NextApiRequest, token: string, what: string, perMinute: number) => {
  await limitShared(`savecard:${what}:ip:${ipOf(req)}`, perMinute, 60);
  await limitShared(`savecard:${what}:link:${shortHash(token)}`, perMinute * 3, 60);
};

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  const token = String(req.query.token || '');
  try {
    if (!TOKEN.test(token)) throw new RouteError('Booking not found', 404);
    const db = userClient('');

    if (req.method === 'GET' && typeof req.query.session === 'string') {
      await guard(req, token, 'done', 20);
      const key = serverKey();
      const setup = await rpc<any>(db, 'savecard_setup', { p_key: key, p_token: token, p_session: req.query.session });
      if (setup.completed) return res.status(200).json(await rpc(db, 'savecard_info', { p_token: token }));
      const saver = cardSaverFor(setup.provider);
      // Only on the gateway and mode the setup was opened with
      if (!saver || setup.gateway?.provider !== setup.provider || setup.gateway?.mode !== setup.mode) {
        throw new RouteError('This company changed its payment gateway, so the card can’t be saved. You can try again from your booking.');
      }
      const query: Record<string, string> = {};
      for (const [k, v] of Object.entries(req.query)) if (typeof v === 'string' && k !== 'token') query[k] = v.slice(0, 200);
      const card = await saver.finish(setup.gateway, { session: req.query.session, provider_ref: setup.provider_ref || null, customer_ref: setup.customer_ref, query });
      if (!card) throw new RouteError('The card wasn’t saved. You can try again from your booking.');
      const info = await rpc(db, 'savecard_done', {
        p_key: key, p_token: token, p_session: req.query.session, p_method: card.method,
        p_brand: card.brand, p_last4: card.last4, p_exp_month: card.exp_month, p_exp_year: card.exp_year, p_agreement: card.agreement
      });
      return res.status(200).json(info);
    }

    if (req.method === 'GET') {
      await guard(req, token, 'get', 60);
      const info = await rpc(db, 'savecard_info', { p_token: token });
      if (!info) throw new RouteError('Booking not found', 404);
      return res.status(200).json(info);
    }

    if (req.method === 'POST') {
      await guard(req, token, 'post', 6);
      const key = serverKey();
      if (req.body?.agree !== true) throw new RouteError('Tick the box to agree before saving your card');
      const c = await rpc<any>(db, 'savecard_context', { p_key: key, p_token: token });
      const saver = cardSaverFor(c.gateway?.provider);
      if (!saver) throw new RouteError('Saving a card isn’t available for this booking');
      const origin = appOrigin(req);
      const setupId = `gs_${randomBytes(16).toString('hex')}`;
      const started = await saver.start(c.gateway, {
        customer_ref: c.customer_ref, contact_id: c.contact_id, name: c.customer_name, email: c.customer_email, phone: c.customer_phone,
        consent: c.consent, setup_id: setupId,
        return_url: `${origin}/book/card-saved?token=${token}&session=${setupId}`,   // Stripe swaps in its own {CHECKOUT_SESSION_ID}
        cancel_url: `${origin}/book/cancel/${token}`,
        booking: c.booking_id, currency: c.currency, company: c.company
      });
      await rpc(db, 'savecard_started', {
        p_key: key, p_token: token, p_session: started.session, p_customer: started.customer, p_ip: ipOf(req), p_provider_ref: started.provider_ref
      });
      return res.status(201).json({ url: started.url });
    }

    res.setHeader('Allow', 'GET, POST');
    return res.status(405).json({ error: 'Use GET or POST' });
  } catch (err) {
    sendError(res, err);
  }
}
