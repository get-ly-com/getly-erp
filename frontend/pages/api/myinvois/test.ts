import type { NextApiRequest, NextApiResponse } from 'next';
import { handle, HttpError, isUuid, userClient } from '@/lib/zatca/server';
import { MyContext, mySrv, validateOwnTin } from '@/lib/myinvois/server';

// Logs in to MyInvois with the saved client ID and secret and checks the company's TIN with LHDN

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const { tenant } = req.body || {};
  if (!isUuid(tenant)) throw new HttpError(400, 'Choose a company');
  const db = userClient(req);
  const ctx = await mySrv<MyContext>(db, 'my_srv_context', { p_tenant: tenant });
  if (ctx.is_demo) throw new HttpError(400, 'Demo companies never connect to LHDN');
  try { res.json(await validateOwnTin(ctx)); }
  catch (err: any) { res.json({ ok: false, message: err.message }); }
});
