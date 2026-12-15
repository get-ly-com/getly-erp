import type { NextApiRequest, NextApiResponse } from 'next';
import { timingSafeEqual } from 'crypto';
import type { SupabaseClient } from '@supabase/supabase-js';
import { cardSaverFor, type FeeCharge } from '@/lib/savedCards';
import { RouteError, appOrigin, sendError, userClient } from '@/lib/serverDb';
import { serviceKey, wakeKey } from '@/lib/serverKeys';

// Charges queued no-show and late-cancel fees to saved cards (migrations 981 and 1040), on the gateway each card was saved with. The database wakes this
// (scheduler.kick_fee_charges, through pg_net, with the X-Einvoice-Key header) whenever a fee is queued;
// a Vercel cron with "Authorization: Bearer $CRON_SECRET" works too. Fees are claimed in the database so two
// runs never charge the same fee, and each charge has the gateway's idempotency key.

export const config = { maxDuration: 60 };

const same = (a: string, b: string) => {
  const x = Buffer.from(a || '');
  const y = Buffer.from(b || '');
  return x.length > 0 && x.length === y.length && timingSafeEqual(x, y);
};

async function rpc<T = any>(db: SupabaseClient, name: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await db.rpc(name, args);
  if (error) throw new RouteError(error.message || 'That didn’t work', 400);
  return data as T;
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  try {
    if (req.method !== 'POST' && req.method !== 'GET') {
      res.setHeader('Allow', 'POST, GET');
      return res.status(405).json({ error: 'Use POST' });
    }
    const key = serviceKey('payments');
    const wake = wakeKey();
    if (!key) throw new RouteError('Not set up', 503);
    const given = String(req.headers['x-einvoice-key'] || '');
    const cron = process.env.CRON_SECRET && same(String(req.headers.authorization || ''), `Bearer ${process.env.CRON_SECRET}`);
    if (!(given && same(given, wake)) && !cron) throw new RouteError('Not allowed', 401);

    const db = userClient('');
    const started = Date.now();
    const done: { fee: string; status: string }[] = [];
    const due = await rpc<any[]>(db, 'feecharge_claim', { p_key: key });
    for (const fee of due || []) {
      let result: FeeCharge;
      if (Date.now() - started > 45000) {
        result = { status: 'failed', ref: null, detail: 'Ran out of time; it will be tried again.' };
      } else if (!fee.method_ref || !fee.customer_ref) {
        result = { status: 'needs_customer', ref: null, detail: 'The saved card was removed. Send the customer the pay link.' };
      } else if (!cardSaverFor(fee.card_provider) || fee.gateway?.provider !== fee.card_provider || fee.gateway?.mode !== fee.card_mode) {
        result = { status: 'needs_customer', ref: null, detail: 'The card was saved with a different payment gateway. Send the customer the pay link.' };
      } else {
        try {
          result = await cardSaverFor(fee.card_provider)!.charge(fee.gateway, {
            amount: Number(fee.amount), currency: fee.currency, customer_ref: fee.customer_ref, method_ref: fee.method_ref,
            agreement_ref: fee.agreement_ref || null, description: fee.description, fee_id: fee.fee_id, attempt: Number(fee.attempt || 1),
            origin: appOrigin(req)
          });
        } catch (err: any) {
          result = { status: 'failed', ref: null, detail: String(err?.message || err).slice(0, 200) };
        }
      }
      try {
        await rpc(db, 'feecharge_result', { p_key: key, p_fee: fee.fee_id, p_status: result.status, p_ref: result.ref, p_detail: result.detail });
        done.push({ fee: fee.fee_id, status: result.status });
      } catch (err: any) {
        console.error('Fee charge result not recorded:', fee.fee_id, err?.message || err);
        done.push({ fee: fee.fee_id, status: `error: ${err?.message || err}` });
      }
    }
    return res.status(200).json({ due: (due || []).length, done });
  } catch (err) {
    sendError(res, err);
  }
}
