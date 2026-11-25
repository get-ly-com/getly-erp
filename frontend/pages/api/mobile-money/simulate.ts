import type { NextApiRequest, NextApiResponse } from 'next';
import { handle, HttpError, isUuid, userClient } from '@/lib/zatca/server';
import { darajaSimulate, mmSrv } from '@/lib/mobileMoneyFeed';

// Test connections only. "daraja" asks the Safaricom sandbox to make a C2B payment, which then
// arrives through the real confirmation callback. "local" records a test payment directly, exactly
// as a callback would, for trying the matching without a Daraja app.

const SANDBOX_MSISDN = '254708374149';

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const { tenant, connection, via } = req.body || {};
  if (!isUuid(tenant) || !isUuid(connection)) throw new HttpError(400, 'Choose a connection');
  const amount = Number(req.body?.amount);
  if (!Number.isFinite(amount) || amount <= 0 || amount > 250000) throw new HttpError(400, 'Enter an amount up to 250,000');
  const accountRef = String(req.body?.account_ref || '').trim().slice(0, 20);
  const db = userClient(req);
  const ctx = await mmSrv(db, 'mm_srv_context', { p_tenant: tenant, p_id: connection });
  if (!ctx.is_manager) throw new HttpError(403, 'Only owners and admins can do this');
  if (ctx.mode !== 'test') throw new HttpError(400, 'Test payments only work on a test connection');

  if (via === 'daraja') {
    if (ctx.provider !== 'mpesa') throw new HttpError(400, 'Only M-Pesa has a payment simulator');
    if (!ctx.registered_at) throw new HttpError(400, 'Register the callback addresses with Safaricom first');
    const out = await darajaSimulate(ctx.secrets, ctx.shortcode, ctx.shortcode_kind, amount, SANDBOX_MSISDN, accountRef);
    return res.json({ sent: true, ...out });
  }
  const result = await mmSrv(db, 'mm_srv_test_payment', {
    p_tenant: tenant, p_id: connection,
    p_data: { amount: Math.round(amount * 100) / 100, account_ref: accountRef, payer: String(req.body?.payer || 'Test customer').slice(0, 80),
      currency: ctx.provider === 'mpesa' ? 'KES' : ctx.currency, date: new Date().toISOString().slice(0, 10) }
  });
  res.json({ result });
});
