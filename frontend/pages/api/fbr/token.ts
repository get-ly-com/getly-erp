import type { NextApiRequest, NextApiResponse } from 'next';
import { handle, HttpError, isUuid, userClient } from '@/lib/zatca/server';
import { fbrSrv } from '@/lib/fbr/server';

// Saves (or removes) an FBR token in Vault. The token goes browser -> this route -> Vault and is
// never sent back to the browser. Managers only (checked in einvoice.fbr_srv_put_token).

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const { tenant, environment, kind, token } = req.body || {};
  if (!isUuid(tenant)) throw new HttpError(400, 'Choose a company');
  if (environment !== 'sandbox' && environment !== 'production') throw new HttpError(400, 'Choose sandbox or production');
  if (kind !== 'di' && kind !== 'pos') throw new HttpError(400, 'Choose which token');
  const value = token == null || token === '' ? null : String(token).trim();
  const db = userClient(req);
  await fbrSrv(db, 'fbr_srv_put_token', { p_tenant: tenant, p_env: environment, p_kind: kind, p_value: value });
  res.json({ saved: value != null });
});
