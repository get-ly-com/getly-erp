import type { NextApiRequest, NextApiResponse } from 'next';
import { handle, HttpError, isUuid, userClient } from '@/lib/zatca/server';
import { gstSrv } from '@/lib/gstIrp/server';

// Saves (or removes, with an empty value) IRP API credentials in Vault. Values go browser -> this
// route -> Vault and are never sent back. Managers only (checked in einvoice.gst_srv_put_secret).

const KINDS = ['api_user', 'api_password', 'client_id', 'client_secret'] as const;

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const { tenant, environment, values } = req.body || {};
  if (!isUuid(tenant)) throw new HttpError(400, 'Choose a company');
  if (environment !== 'sandbox' && environment !== 'production') throw new HttpError(400, 'Choose sandbox or production');
  if (!values || typeof values !== 'object') throw new HttpError(400, 'Nothing to save');
  const db = userClient(req);
  const saved: string[] = [];
  for (const kind of KINDS) {
    if (!(kind in values)) continue;
    const raw = values[kind];
    const value = raw == null || String(raw).trim() === '' ? null : String(raw).trim();
    await gstSrv(db, 'gst_srv_put_secret', { p_tenant: tenant, p_env: environment, p_kind: kind, p_value: value });
    saved.push(kind);
  }
  res.json({ saved });
});
