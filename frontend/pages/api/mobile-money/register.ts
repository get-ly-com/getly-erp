import type { NextApiRequest, NextApiResponse } from 'next';
import { appOrigin } from '@/lib/serverDb';
import { handle, HttpError, isUuid, userClient } from '@/lib/zatca/server';
import { darajaRegister, mmSrv } from '@/lib/mobileMoneyFeed';

// Tells Safaricom where to send the paybill/till's payments (C2B Register URL v2). In the sandbox
// this can be repeated; in production Safaricom takes it once, so changing it later means deleting
// the URLs on the Daraja portal (URL Management) first.

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const { tenant, connection } = req.body || {};
  if (!isUuid(tenant) || !isUuid(connection)) throw new HttpError(400, 'Choose a connection');
  const db = userClient(req);
  const ctx = await mmSrv(db, 'mm_srv_context', { p_tenant: tenant, p_id: connection });
  if (!ctx.is_manager) throw new HttpError(403, 'Only owners and admins can do this');
  if (ctx.provider !== 'mpesa') throw new HttpError(400, 'Only M-Pesa needs its addresses registered');
  const origin = appOrigin(req);
  if (ctx.mode === 'live' && !origin.startsWith('https://')) throw new HttpError(400, 'Safaricom needs an https address');
  try {
    const out = await darajaRegister(ctx.mode, ctx.secrets, ctx.shortcode, origin, ctx.url_token);
    await mmSrv(db, 'mm_srv_registered', { p_tenant: tenant, p_id: connection, p_error: null });
    res.json({ registered: true, ...out });
  } catch (err: any) {
    await mmSrv(db, 'mm_srv_registered', { p_tenant: tenant, p_id: connection, p_error: String(err?.message || 'Registration failed').slice(0, 300) }).catch(() => null);
    throw err;
  }
});
