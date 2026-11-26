import type { NextApiRequest, NextApiResponse } from 'next';
import { handle, HttpError, isUuid, srv, userClient } from '@/lib/zatca/server';

// Saves the secret part of the Egypt (ETA) or Kenya (eTIMS) setup straight into Vault through
// einvoice.srv_direct_secrets (managers only). Values are never sent back to the browser; the
// screen only learns whether each one is set. An empty string clears a secret.

const ALLOWED: Record<string, string[]> = {
  eta: ['client_id', 'client_secret', 'signer_token', 'signing_key', 'pos_key'],
  etims: ['cmc_key'],
  verifactu: ['cert_pfx', 'cert_password'],
  mydata: ['user_id', 'subscription_key'],
  dian: ['cert_pem', 'key_pem', 'software_pin', 'technical_key']
};

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const { tenant, scheme, secrets } = req.body || {};
  if (!isUuid(tenant)) throw new HttpError(400, 'Choose a company first');
  if (!ALLOWED[scheme]) throw new HttpError(400, 'Unknown e-invoicing system');
  if (!secrets || typeof secrets !== 'object') throw new HttpError(400, 'Nothing to save');
  const data: Record<string, string> = {};
  for (const [k, v] of Object.entries(secrets)) {
    if (!ALLOWED[scheme].includes(k)) throw new HttpError(400, `Unknown field ${k}`);
    if (typeof v !== 'string') continue;
    const value = v.trim();
    if (k === 'signing_key' && value && !/-----BEGIN (RSA |EC |ENCRYPTED )?PRIVATE KEY-----/.test(value)) throw new HttpError(400, 'The private key must be in PEM format (-----BEGIN PRIVATE KEY-----)');
    if (k === 'signing_key' && /ENCRYPTED/.test(value)) throw new HttpError(400, 'Paste the private key without a password');
    if (k === 'cert_pfx' && value && !/^[A-Za-z0-9+/=\s]+$/.test(value)) throw new HttpError(400, 'Upload the certificate file (.p12 or .pfx)');
    if (k === 'cert_pem' && value && !value.includes('-----BEGIN CERTIFICATE-----')) throw new HttpError(400, 'Paste the certificate in PEM format (-----BEGIN CERTIFICATE-----)');
    if (k === 'key_pem' && value && (!/-----BEGIN (RSA )?PRIVATE KEY-----/.test(value) || /ENCRYPTED/.test(value))) throw new HttpError(400, 'Paste the private key in PEM format, without a password (-----BEGIN PRIVATE KEY-----)');
    data[k] = k === 'cert_pfx' ? value.replace(/\s+/g, '') : value;
  }
  const db = userClient(req);
  await srv(db, 'srv_direct_secrets', { p_tenant: tenant, p_scheme: scheme, p_data: data });
  res.json({ ok: true });
});
