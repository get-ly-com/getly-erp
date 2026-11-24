import type { NextApiRequest, NextApiResponse } from 'next';
import type { SupabaseClient } from '@supabase/supabase-js';
import { StripeError, stripe, toMinor } from '@/lib/issuing';
import { RouteError, limit, sendError, signedIn, subOf } from '@/lib/serverDb';

// POST /api/market/connect — Stripe Connect payouts for marketplace sellers, on the company's own Stripe
// account (the one saved for card payments). Separate charges and transfers: buyers pay the company as
// today; this sends each seller's net amount from the company's Stripe balance to the seller's Express
// connected account.
//   { tenant, action: 'onboard', seller }     create the seller's Express account (once) and a hosted onboarding link
//   { tenant, action: 'refresh', seller }     read the account back from Stripe: can it receive transfers yet?
//   { tenant, action: 'transfer', payout? }   send every payout that's due (or one), each exactly once
// The Stripe key is read from Vault by market.connect_context, which only answers this server
// (EINVOICE_SERVER_KEY) and only for an owner or admin.

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const serverKey = () => {
  const key = process.env.EINVOICE_SERVER_KEY || '';
  if (key.length < 32) throw new RouteError('Stripe Connect isn’t switched on for this server yet', 503);
  return key;
};

async function rpc<T = any>(db: SupabaseClient, name: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await db.schema('market').rpc(name, args);
  if (error) throw new RouteError(error.message || 'That didn’t work', error.code === '42501' ? 403 : 400);
  return data as T;
}

// Stripe's own words for the key problem point at card issuing; say where this key lives instead
async function call<T = any>(secret: string, method: 'GET' | 'POST', path: string, body?: Record<string, unknown>, idem?: string) {
  try { return await stripe<T>(secret, method, path, body, idem); } catch (err) {
    if (err instanceof StripeError && /refused the key/.test(err.message)) throw new StripeError('Stripe refused the key. Check the Stripe card payments key in Shop settings.', 502);
    throw err;
  }
}

const modeOf = (secret: string) => (secret.startsWith('sk_live_') || secret.startsWith('rk_live_') ? 'live' : 'test');

// What an Express account's state means for paying the seller
export function accountStatus(acct: any) {
  const transfers = acct?.capabilities?.transfers === 'active';
  const due: string[] = [...(acct?.requirements?.currently_due || []), ...(acct?.requirements?.past_due || [])];
  const disabled = acct?.requirements?.disabled_reason || null;
  const status = transfers && acct?.details_submitted && !disabled ? 'ready' : disabled && acct?.details_submitted ? 'restricted' : 'onboarding';
  return { status, transfers_active: transfers, due: [...new Set(due)].join(', ') || (disabled ? `Stripe: ${disabled}` : '') };
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    const { token, tenant, db } = signedIn(req);
    const key = serverKey();
    limit(`connect:${subOf(token) || token.slice(-16)}`, 20);
    const body = req.body || {};
    const origin = `https://${String(req.headers['x-forwarded-host'] || req.headers.host || 'api.get-ly.com').split(',')[0].trim()}`;

    if (body.action === 'onboard' || body.action === 'refresh') {
      const seller = String(body.seller || '');
      if (!UUID.test(seller)) throw new RouteError('Seller not found');
      const ctx = await rpc<any>(db, 'connect_context', { p_key: key, p_tenant: tenant, p_seller: seller });
      const s = ctx.seller;
      const mode = modeOf(ctx.secret);
      if (s.stripe_account_id && s.stripe_mode && s.stripe_mode !== mode) {
        throw new RouteError(`This seller was set up in Stripe ${s.stripe_mode} mode, but your Stripe key is now ${mode}. Set the seller up again in ${mode} mode.`);
      }
      let account: string = s.stripe_account_id || '';
      if (!account) {
        if (body.action === 'refresh') throw new RouteError('This seller hasn’t started Stripe onboarding yet');
        if (s.status === 'removed') throw new RouteError('This seller has been removed');
        const country = /^[A-Z]{2}$/.test(String(ctx.country || '')) ? ctx.country : undefined;
        const created = await call<any>(ctx.secret, 'POST', '/accounts', {
          type: 'express',
          ...(country ? { country } : {}),
          ...(s.email ? { email: s.email } : {}),
          business_profile: { name: s.name },
          capabilities: { transfers: { requested: true } },
          metadata: { getly_tenant: tenant, getly_seller: s.id }
        }, `getly-acct-${tenant}-${s.id}`);
        account = created.id;
        await rpc(db, 'connect_save', { p_key: key, p_tenant: tenant, p_seller: s.id, p_data: { account_id: account, mode, ...accountStatus(created) } });
      }
      if (body.action === 'refresh') {
        const acct = await call<any>(ctx.secret, 'GET', `/accounts/${encodeURIComponent(account)}`);
        const saved = await rpc(db, 'connect_save', { p_key: key, p_tenant: tenant, p_seller: s.id, p_data: { account_id: account, mode, ...accountStatus(acct) } });
        return res.status(200).json({ ok: true, ...saved, due: accountStatus(acct).due });
      }
      const back = `${origin}/dashboard/partners/sellers?seller=${s.id}&stripe=`;
      const link = await call<any>(ctx.secret, 'POST', '/account_links', {
        account, type: 'account_onboarding', refresh_url: `${back}retry`, return_url: `${back}done`
      });
      return res.status(200).json({ ok: true, account, url: link.url, expires_at: link.expires_at });
    }

    if (body.action === 'transfer') {
      const only = body.payout ? String(body.payout) : null;
      if (only && !UUID.test(only)) throw new RouteError('Payout not found');
      const ctx = await rpc<any>(db, 'connect_context', { p_key: key, p_tenant: tenant, p_seller: null });
      const mode = modeOf(ctx.secret);
      const due = await rpc<any[]>(db, 'connect_due', { p_key: key, p_tenant: tenant, p_payout: only });
      const results: any[] = [];
      for (const p of due) {
        if (!p.ready || !p.account) { results.push({ id: p.id, number: p.number, status: 'waiting', reason: `${p.seller} hasn’t finished Stripe onboarding` }); continue; }
        if (p.mode && p.mode !== mode) { results.push({ id: p.id, number: p.number, status: 'waiting', reason: `${p.seller} is set up in Stripe ${p.mode} mode, your key is ${mode}` }); continue; }
        try {
          const tr = await call<any>(ctx.secret, 'POST', '/transfers', {
            amount: toMinor(Number(p.net), p.currency), currency: String(p.currency).toLowerCase(), destination: p.account,
            transfer_group: p.number, description: `Marketplace payout ${p.number}`, metadata: { getly_tenant: tenant, getly_payout: p.id }
          }, `getly-payout-${p.id}-${Number(p.attempt) || 0}`);
          const saved = await rpc<any>(db, 'connect_record', { p_key: key, p_tenant: tenant, p_payout: p.id, p_transfer: tr.id, p_error: null, p_definite: true });
          results.push({ id: p.id, number: p.number, status: 'sent', transfer: tr.id, bill_paid: saved.bill_paid, bill_error: saved.bill_error || null });
        } catch (err: any) {
          if (!(err instanceof StripeError)) throw err;
          // "Stripe said: …" is a refusal (no transfer was made); anything else (timeout, network) is unknown,
          // so the next try reuses the same idempotency key and Stripe returns the transfer if it was made
          const definite = err.message.startsWith('Stripe said:') || /refused the key/.test(err.message);
          await rpc(db, 'connect_record', { p_key: key, p_tenant: tenant, p_payout: p.id, p_transfer: null, p_error: err.message, p_definite: definite });
          results.push({ id: p.id, number: p.number, status: 'failed', reason: err.message });
        }
      }
      return res.status(200).json({ ok: true, mode, results, connect_account_set: !!ctx.connect_account_id });
    }

    throw new RouteError('Unknown action');
  } catch (err) {
    sendError(res, err instanceof StripeError ? new RouteError(err.message, err.status) : err);
  }
}
