import type { NextApiRequest, NextApiResponse } from 'next';
import type { SupabaseClient } from '@supabase/supabase-js';
import { StripeError, cardBody, stripe } from '@/lib/issuing';
import { RouteError, limit, sendError, signedIn, subOf } from '@/lib/serverDb';

// POST /api/spend/issuing
//   { tenant, action: 'issue', employee, policy?, name, per_txn?, monthly?, address: {line1, city, postal_code, country, state?} }
//   { tenant, action: 'status', card, status: 'active' | 'inactive' | 'canceled' }   (unfreeze / freeze / cancel)
//   { tenant, action: 'reveal_start', card }          publishable key and Stripe card id, so Stripe.js can make a nonce
//   { tenant, action: 'reveal', card, nonce }         ephemeral key for Stripe's Issuing Elements to show the card (logged)
// Issues virtual company cards through the company's own Stripe Issuing account. The Stripe key is read
// from Vault by spend.issuing_server_context, which only answers this server (EINVOICE_SERVER_KEY).
// Card numbers and CVCs never pass through Get-ly: Stripe's Issuing Elements draw them in Stripe's own
// iframes, using a short-lived ephemeral key for that one card. Only the cardholder or an owner or admin
// can reveal a card, and each reveal is logged (spend.card_reveals).

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const serverKey = () => {
  const key = process.env.EINVOICE_SERVER_KEY || '';
  if (key.length < 32) throw new RouteError('Card issuing isn’t switched on for this server yet', 503);
  return key;
};

async function rpc<T = any>(db: SupabaseClient, name: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await db.schema('spend').rpc(name, args);
  if (error) throw new RouteError(error.message || 'That didn’t work', error.code === '42501' ? 403 : 400);
  return data as T;
}

const money = (v: unknown) => {
  if (v === null || v === undefined || v === '') return null;
  const n = Math.round(Number(v) * 100) / 100;
  if (!(n > 0) || n > 10000000) throw new RouteError('Limits must be more than zero');
  return n;
};

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    const { token, tenant, db } = signedIn(req);
    const key = serverKey();
    limit(`issuing:${subOf(token) || token.slice(-16)}`, 20);
    const body = req.body || {};

    if (body.action === 'reveal_start' || body.action === 'reveal') {
      const card = String(body.card || '');
      if (!UUID.test(card)) throw new RouteError('Card not found');
      const start = body.action === 'reveal_start';
      const ctx = await rpc<any>(db, 'issuing_reveal_context', { p_key: key, p_tenant: tenant, p_card: card, p_log: !start });
      if (start) return res.status(200).json({ ok: true, publishable_key: ctx.publishable_key, provider_card_id: ctx.provider_card_id, mode: ctx.mode });
      const nonce = String(body.nonce || '');
      if (!/^ephkn_(pub_)?[A-Za-z0-9_]{8,200}$/.test(nonce)) throw new RouteError('Stripe didn’t give a valid nonce; try again');
      // Issuing Elements need the ephemeral key made with this API version
      const eph = await stripe<any>(ctx.secret, 'POST', '/ephemeral_keys', { issuing_card: ctx.provider_card_id, nonce }, undefined, { 'Stripe-Version': '2020-03-02' });
      return res.status(200).json({ ok: true, ephemeral_key_secret: eph.secret, provider_card_id: ctx.provider_card_id, nonce, expires: eph.expires });
    }

    if (body.action === 'issue') {
      const employee = String(body.employee || '');
      const policy = body.policy ? String(body.policy) : null;
      if (!UUID.test(employee)) throw new RouteError('Choose who the card is for');
      if (policy && !UUID.test(policy)) throw new RouteError('Spend policy not found');
      const name = String(body.name || '').trim().slice(0, 60);
      if (!name) throw new RouteError('Give the card a name');
      const ctx = await rpc<any>(db, 'issuing_server_context', { p_key: key, p_tenant: tenant, p_employee: employee, p_policy: policy });
      const perTxn = money(body.per_txn) ?? (ctx.policy?.period === 'item' ? Number(ctx.policy.limit_amount) || null : null);
      const monthly = money(body.monthly);
      const categories: string[] | null = ctx.policy?.categories || null;
      const e = ctx.employee;

      let cardholder: string = e.cardholder_id || '';
      if (!cardholder) {
        const a = body.address || {};
        const address = {
          line1: String(a.line1 || '').trim().slice(0, 200), city: String(a.city || '').trim().slice(0, 100),
          postal_code: String(a.postal_code || '').trim().slice(0, 20), country: String(a.country || '').trim().toUpperCase().slice(0, 2),
          ...(a.state ? { state: String(a.state).trim().slice(0, 100) } : {})
        };
        if (!address.line1 || !address.city || !address.postal_code || !/^[A-Z]{2}$/.test(address.country)) {
          throw new RouteError('Stripe needs a billing address for the card holder: street, city, postcode and country');
        }
        const holder = await stripe<any>(ctx.secret, 'POST', '/issuing/cardholders', {
          type: 'individual',
          name: `${e.first_name} ${e.last_name || ''}`.trim().slice(0, 24),
          ...(e.email ? { email: e.email } : {}),
          ...(e.phone && /^\+\d{6,15}$/.test(String(e.phone).replace(/[\s-]/g, '')) ? { phone_number: String(e.phone).replace(/[\s-]/g, '') } : {}),
          individual: { first_name: e.first_name, last_name: e.last_name || e.first_name },
          billing: { address },
          status: 'active',
          metadata: { getly_tenant: tenant, getly_employee: employee }
        }, `getly-holder-${tenant}-${employee}-${ctx.mode}`);
        cardholder = holder.id;
      }

      const card = await stripe<any>(ctx.secret, 'POST', '/issuing/cards', {
        ...cardBody({ cardholder, currency: ctx.currency, perTxn, monthly, categories }),
        metadata: { getly_tenant: tenant, getly_employee: employee }
      });
      const saved = await rpc<any>(db, 'issuing_record_card', { p_key: key, p_tenant: tenant, p_data: {
        employee_id: employee, name, last4: card.last4, brand: card.brand, provider_card_id: card.id, cardholder_id: cardholder,
        status: card.status, exp_month: card.exp_month, exp_year: card.exp_year, per_txn_limit: perTxn, monthly_limit: monthly,
        allowed_categories: categories, policy_id: policy
      } });
      return res.status(200).json({ id: saved.id, last4: saved.last4, mode: ctx.mode });
    }

    if (body.action === 'status') {
      const id = String(body.card || '');
      const status = String(body.status || '');
      if (!UUID.test(id)) throw new RouteError('Card not found', 404);
      if (!['active', 'inactive', 'canceled'].includes(status)) throw new RouteError('Unknown card status');
      const ctx = await rpc<any>(db, 'issuing_server_context', { p_key: key, p_tenant: tenant });
      const cards = await rpc<any[]>(db, 'issued_cards', { p_tenant: tenant });
      const card = cards.find((c) => c.id === id);
      if (!card?.provider_card_id) throw new RouteError('Card not found', 404);
      if (card.provider_status === 'canceled') throw new RouteError('This card is cancelled for good');
      const out = await stripe<any>(ctx.secret, 'POST', `/issuing/cards/${encodeURIComponent(card.provider_card_id)}`, {
        status
      });
      await rpc(db, 'issuing_record_card', { p_key: key, p_tenant: tenant, p_data: { card_id: id, status: out.status || status } });
      return res.status(200).json({ id, status: out.status || status });
    }

    throw new RouteError('Unknown action');
  } catch (err) {
    sendError(res, err instanceof StripeError ? new RouteError(err.message, err.status) : err);
  }
}
