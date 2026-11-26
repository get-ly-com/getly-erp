import type { NextApiRequest, NextApiResponse } from 'next';
import { appOrigin } from '@/lib/serverDb';
import { handle, HttpError, isUuid, userClient } from '@/lib/zatca/server';
import { mmSrv, momoCallbackUrl, momoRequestToPay } from '@/lib/mobileMoneyFeed';

// Asks a customer to pay an invoice from their MTN MoMo wallet (Collections request to pay).
// The customer approves on their phone; MoMo then calls back and the payment lands in the feed.

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const { tenant, connection, invoice, phone } = req.body || {};
  if (!isUuid(tenant) || !isUuid(connection) || !isUuid(invoice)) throw new HttpError(400, 'Choose an invoice');
  const amount = req.body?.amount == null || req.body.amount === '' ? null : Number(req.body.amount);
  if (amount != null && (!Number.isFinite(amount) || amount <= 0)) throw new HttpError(400, 'Enter an amount');
  const db = userClient(req);
  const ctx = await mmSrv(db, 'mm_srv_context', { p_tenant: tenant, p_id: connection });
  const r = await mmSrv(db, 'mm_srv_momo_request', { p_tenant: tenant, p_id: connection, p_invoice: invoice, p_phone: String(phone || ''), p_amount: amount });
  try {
    await momoRequestToPay(ctx.mode, ctx.config, ctx.secrets, {
      reference_id: r.reference_id, amount: Number(r.amount), currency: r.currency, external_id: r.external_id, phone: r.phone,
      callback: momoCallbackUrl(appOrigin(req), r.url_token, r.reference_id), note: `Invoice ${r.external_id}`
    });
  } catch (err: any) {
    await mmSrv(db, 'mm_srv_momo_sent', { p_tenant: tenant, p_request: r.id, p_error: String(err?.message || 'Not sent').slice(0, 300) }).catch(() => null);
    throw err;
  }
  await mmSrv(db, 'mm_srv_momo_sent', { p_tenant: tenant, p_request: r.id, p_error: null });
  res.json({ sent: true, reference_id: r.reference_id });
});
