import type { NextApiRequest, NextApiResponse } from 'next';
import { timingSafeEqual } from 'crypto';
import type { SupabaseClient } from '@supabase/supabase-js';
import { cardSaverFor, type FeeCharge } from '@/lib/savedCards';
import { serviceKey, wakeKey } from '@/lib/serverKeys';
import { RouteError, appOrigin, sendError, userClient } from '@/lib/serverDb';

// Charges subscription invoices to the customer's saved card, on the company's OWN gateway (migration 6970).
// The database wakes this hourly (billing.kick_charges, through pg_net, with the X-Einvoice-Key header) when
// something may be due; a Vercel cron with "Authorization: Bearer $CRON_SECRET" works too. Invoices are claimed
// in the database so two runs never charge the same one, and each try has the gateway's idempotency key.
// Every answer becomes a payment attempt, so the company's retry rules and dunning emails take it from there.

export const config = { maxDuration: 60 };

const TIME_BUDGET_MS = 45000;

const same = (a: string, b: string) => {
  const x = Buffer.from(a);
  const y = Buffer.from(b);
  return x.length === y.length && timingSafeEqual(x, y);
};

async function rpc<T = any>(db: SupabaseClient, name: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await db.rpc(name, args);
  if (error) throw new RouteError(error.message || 'That didn’t work', 400);
  return data as T;
}

// The retry rules are per decline reason; the adapters give a sentence, so read the reason back out of it
export const declineCode = (result: FeeCharge): string | null => {
  if (result.status === 'charged' || result.status === 'pending') return null;
  const text = String(result.detail || '').toLowerCase();
  if (/insufficient|not enough/.test(text)) return 'insufficient_funds';
  if (/expired/.test(text)) return 'expired_card';
  if (/do not honou?r|do_not_honou?r/.test(text)) return 'do_not_honor';
  if (/declined/.test(text)) return 'card_declined';
  return 'other';
};

async function chargeOne(item: any, origin: string): Promise<FeeCharge> {
  const saver = cardSaverFor(item.card_provider);
  if (!item.method_ref || !item.customer_ref) {
    return { status: 'needs_customer', ref: null, detail: 'The saved card was removed. Send the customer the pay link.' };
  }
  if (!saver || item.gateway?.provider !== item.card_provider || item.gateway?.mode !== item.card_mode) {
    return { status: 'needs_customer', ref: null, detail: 'The card was saved with a different payment gateway. Ask the customer to add their card again.' };
  }
  try {
    return await saver.charge(item.gateway, {
      amount: Number(item.amount), currency: item.currency, customer_ref: item.customer_ref, method_ref: item.method_ref,
      agreement_ref: item.agreement_ref || null, description: item.description,
      // one idempotency key per invoice try: a repeated run can never charge the same try twice
      fee_id: `sub-${item.charge_id}`, attempt: Number(item.try || 1), origin
    });
  } catch (err: any) {
    return { status: 'failed', ref: null, detail: String(err?.message || err).slice(0, 200) };
  }
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  try {
    if (req.method !== 'POST' && req.method !== 'GET') {
      res.setHeader('Allow', 'POST, GET');
      return res.status(405).json({ error: 'Use POST' });
    }
    // pg_cron wakes this with the shared wake key; the database functions only take the payments service key
    const key = serviceKey('payments');
    const wake = wakeKey();
    if (!key) throw new RouteError('Not set up', 503);
    const given = String(req.headers['x-einvoice-key'] || '');
    const cron = process.env.CRON_SECRET && same(String(req.headers.authorization || ''), `Bearer ${process.env.CRON_SECRET}`);
    if (!(wake && given && same(given, wake)) && !cron) throw new RouteError('Not allowed', 401);

    const db = userClient('');
    const started = Date.now();
    const origin = appOrigin(req);
    const done: { charge: string; status: string }[] = [];
    const due = await rpc<any[]>(db, 'subcharge_claim', { p_key: key });
    for (const item of due || []) {
      const result: FeeCharge = Date.now() - started > TIME_BUDGET_MS
        ? { status: 'failed', ref: null, detail: 'Ran out of time; it will be tried again.' }
        : await chargeOne(item, origin);
      try {
        if (result.status === 'pending' && result.ref) {
          // a bank debit: it stays pending until the gateway's webhook says it arrived (subhook_settle)
          await rpc(db, 'subcharge_pending', { p_key: key, p_charge: item.charge_id, p_ref: result.ref });
          done.push({ charge: item.charge_id, status: 'pending' });
          continue;
        }
        await rpc(db, 'subcharge_result', {
          p_key: key, p_charge: item.charge_id, p_status: result.status, p_ref: result.ref, p_detail: result.detail, p_decline: declineCode(result)
        });
        done.push({ charge: item.charge_id, status: result.status });
      } catch (err: any) {
        console.error('Subscription charge result not recorded:', item.charge_id, err?.message || err);
        done.push({ charge: item.charge_id, status: 'not_recorded' });
      }
    }
    return res.status(200).json({ due: (due || []).length, done });
  } catch (err) {
    sendError(res, err);
  }
}
