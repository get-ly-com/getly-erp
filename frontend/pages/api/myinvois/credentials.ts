import { X509Certificate, createPrivateKey } from 'crypto';
import type { NextApiRequest, NextApiResponse } from 'next';
import { handle, HttpError, isUuid, userClient } from '@/lib/zatca/server';
import { mySrv } from '@/lib/myinvois/server';

// Saves (or removes) a MyInvois credential in Vault: the client ID and secret from the MyInvois
// portal, and the signing certificate and private key (PEM). They go browser -> this route -> Vault
// and are never sent back to the browser. Managers only (checked in einvoice.my_srv_put_secret).

const KINDS = ['client_id', 'client_secret', 'cert', 'key'];

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const { tenant, environment, kind, value } = req.body || {};
  if (!isUuid(tenant)) throw new HttpError(400, 'Choose a company');
  if (environment !== 'sandbox' && environment !== 'production') throw new HttpError(400, 'Choose sandbox or production');
  if (!KINDS.includes(kind)) throw new HttpError(400, 'Choose which credential');
  const v = value == null || value === '' ? null : String(value).trim();
  if (v && (kind === 'client_id' || kind === 'client_secret') && /\s/.test(v)) throw new HttpError(400, 'That has spaces in it. Paste it exactly as the MyInvois portal shows it.');
  if (v && kind === 'cert') {
    try {
      const c = new X509Certificate(v);
      if (new Date(c.validTo).getTime() < Date.now()) throw new HttpError(400, `That certificate expired on ${c.validTo}.`);
    } catch (err: any) { if (err instanceof HttpError) throw err; throw new HttpError(400, 'That isn’t a certificate in PEM form (it should start with -----BEGIN CERTIFICATE-----).'); }
  }
  if (v && kind === 'key') {
    try {
      const k = createPrivateKey(v);
      if (k.asymmetricKeyType !== 'rsa') throw new HttpError(400, 'MyInvois signatures use RSA keys. This key is a different kind.');
    } catch (err: any) { if (err instanceof HttpError) throw err; throw new HttpError(400, 'That isn’t a private key in PEM form, or it has a password on it. Export it without a password.'); }
  }
  const db = userClient(req);
  await mySrv(db, 'my_srv_put_secret', { p_tenant: tenant, p_env: environment, p_kind: kind, p_value: v });
  res.json({ saved: v != null });
});
