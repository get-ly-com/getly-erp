import type { NextApiRequest, NextApiResponse } from 'next';
import type { SupabaseClient } from '@supabase/supabase-js';
import { serviceKey } from '@/lib/serverKeys';
import { RouteError, clientIp, limitShared, sendError, shortHash, userClient } from '@/lib/serverDb';

// A company's public pricing page (migrations 6971, 6972).
//   GET  /api/billing/pricing/:token                -> company name, title and the plans it shows
//   GET  /api/billing/pricing/:token?promo=CODE     -> what a promo code gives
//   POST /api/billing/pricing/:token                -> { plan, name, email, promo? } emails a confirmation link; nothing is created yet
//   POST /api/billing/pricing/:token?confirm=<hex>  -> the link from that email: creates the subscription, returns
//                                                      { next: /billing/:portal_token } where the card is saved on the company's own gateway

const TOKEN = /^[0-9a-f]{32}$/;
const UUID = /^[0-9a-f-]{36}$/;
const CONFIRM = /^[0-9a-f]{64}$/;

async function rpc<T = any>(db: SupabaseClient, name: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await db.rpc(name, args);
  if (error) {
    const off = error.code === '42501';
    throw new RouteError(off ? 'Sign-ups aren’t switched on for this server yet' : (error.code === 'P0001' && error.message ? error.message : 'That didn’t work. Please try again.'), off ? 503 : 400);
  }
  return data as T;
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  const token = String(req.query.token || '');
  const ip = clientIp(req) || 'unknown';
  try {
    if (!TOKEN.test(token)) throw new RouteError('Page not found', 404);
    const db = userClient('');

    if (req.method === 'GET' && typeof req.query.promo === 'string') {
      await limitShared(`subprice:promo:ip:${ip}`, 10, 600);
      return res.status(200).json(await rpc(db, 'subprice_promo', { p_token: token, p_code: req.query.promo.slice(0, 40) }));
    }
    if (req.method === 'POST' && typeof req.query.confirm === 'string') {
      await limitShared(`subprice:confirm:ip:${ip}`, 20, 600);
      if (!CONFIRM.test(req.query.confirm)) throw new RouteError('This link isn’t valid');
      const key = serviceKey('payments');
      if (!key) throw new RouteError('Sign-ups aren’t switched on for this server yet', 503);
      const out = await rpc<any>(db, 'subprice_confirm', { p_key: key, p_confirm: req.query.confirm });
      return res.status(200).json({ next: `/billing/${out.portal_token}` });
    }
    if (req.method === 'GET') {
      await limitShared(`subprice:get:ip:${ip}`, 60, 60);
      const info = await rpc(db, 'subprice_info', { p_token: token });
      if (!info) throw new RouteError('Page not found', 404);
      return res.status(200).json(info);
    }
    if (req.method === 'POST') {
      await limitShared(`subprice:post:ip:${ip}`, 5, 600);
      await limitShared(`subprice:post:page:${shortHash(token)}`, 60, 600);
      const { plan, name, email, promo } = req.body || {};
      if (typeof plan !== 'string' || !UUID.test(plan)) throw new RouteError('Choose a plan');
      if (typeof name !== 'string' || typeof email !== 'string') throw new RouteError('Enter your name and email');
      const key = serviceKey('payments');
      if (!key) throw new RouteError('Sign-ups aren’t switched on for this server yet', 503);
      const out = await rpc<any>(db, 'subprice_signup', {
        p_key: key, p_token: token, p_plan: plan, p_name: name.slice(0, 120), p_email: email.slice(0, 200),
        p_promo: typeof promo === 'string' && promo.trim() ? promo.slice(0, 40) : null
      });
      return res.status(201).json({ sent: !!out?.sent });
    }
    res.setHeader('Allow', 'GET, POST');
    return res.status(405).json({ error: 'Use GET or POST' });
  } catch (err) {
    sendError(res, err);
  }
}
