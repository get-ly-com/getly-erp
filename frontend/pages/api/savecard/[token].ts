import type { NextApiRequest, NextApiResponse } from 'next';
import type { SupabaseClient } from '@supabase/supabase-js';
import { finishCardSetup, startCardSetup } from '@/lib/savedCards';
import { RouteError, appOrigin, limit, sendError, userClient } from '@/lib/serverDb';

// Save a card for no-show and late-cancel fees, from the public booking pages (migration 981).
//   GET  /api/savecard/:token                 -> may this booking save a card, and is one saved (no secrets)
//   POST /api/savecard/:token                 -> starts a Stripe Checkout setup page, returns { url }
//   GET  /api/savecard/:token?session=cs_...  -> after Stripe sends the customer back: checks the setup with Stripe and saves the card
// :token is the booking's manage token. Gateway keys and card ids only move between the server, the database
// (with the server key) and Stripe.

const TOKEN = /^[0-9a-f]{64}$/;

const serverKey = () => {
  const key = process.env.EINVOICE_SERVER_KEY || '';
  if (key.length < 32) throw new RouteError('Online payments aren’t switched on for this server yet', 503);
  return key;
};

async function rpc<T = any>(db: SupabaseClient, name: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await db.rpc(name, args);
  if (error) throw new RouteError(error.code === '42501' ? 'Online payments aren’t switched on for this server yet' : (error.message || 'That didn’t work'), error.code === '42501' ? 503 : 400);
  return data as T;
}

const ipOf = (req: NextApiRequest) => String(req.headers['x-forwarded-for'] || req.socket?.remoteAddress || '').split(',')[0].trim() || 'unknown';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  const token = String(req.query.token || '');
  try {
    if (!TOKEN.test(token)) throw new RouteError('Booking not found', 404);
    const db = userClient('');

    if (req.method === 'GET' && typeof req.query.session === 'string') {
      limit(`savecard:done:${ipOf(req)}`, 20);
      const key = serverKey();
      const setup = await rpc<any>(db, 'savecard_setup', { p_key: key, p_token: token, p_session: req.query.session });
      if (setup.completed) return res.status(200).json(await rpc(db, 'savecard_info', { p_token: token }));
      if (setup.gateway?.provider !== 'stripe') throw new RouteError('This company no longer uses Stripe, so the card can’t be saved');
      const card = await finishCardSetup(setup.gateway.secret, req.query.session, setup.customer_ref);
      if (!card) throw new RouteError('The card wasn’t saved. You can try again from your booking.');
      const info = await rpc(db, 'savecard_done', {
        p_key: key, p_token: token, p_session: req.query.session, p_method: card.method,
        p_brand: card.brand, p_last4: card.last4, p_exp_month: card.exp_month, p_exp_year: card.exp_year
      });
      return res.status(200).json(info);
    }

    if (req.method === 'GET') {
      limit(`savecard:get:${ipOf(req)}`, 60);
      const info = await rpc(db, 'savecard_info', { p_token: token });
      if (!info) throw new RouteError('Booking not found', 404);
      return res.status(200).json(info);
    }

    if (req.method === 'POST') {
      limit(`savecard:post:${ipOf(req)}`, 6);
      const key = serverKey();
      if (req.body?.agree !== true) throw new RouteError('Tick the box to agree before saving your card');
      const c = await rpc<any>(db, 'savecard_context', { p_key: key, p_token: token });
      if (c.gateway?.provider !== 'stripe') throw new RouteError('Saving a card isn’t available for this booking');
      const origin = appOrigin(req);
      const started = await startCardSetup(c.gateway.secret, {
        customer_ref: c.customer_ref, name: c.customer_name, email: c.customer_email, consent: c.consent,
        success_url: `${origin}/book/card-saved?token=${token}&session={CHECKOUT_SESSION_ID}`,
        cancel_url: `${origin}/book/cancel/${token}`,
        booking: c.booking_id
      });
      await rpc(db, 'savecard_started', { p_key: key, p_token: token, p_session: started.session, p_customer: started.customer, p_ip: ipOf(req) });
      return res.status(201).json({ url: started.url });
    }

    res.setHeader('Allow', 'GET, POST');
    return res.status(405).json({ error: 'Use GET or POST' });
  } catch (err) {
    sendError(res, err);
  }
}
