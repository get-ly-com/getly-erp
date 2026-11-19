import type { NextApiRequest, NextApiResponse } from 'next';
import { authorizationFacts, transactionFacts, verifyStripeSignature } from '@/lib/issuing';
import { userClient } from '@/lib/serverDb';

// Stripe Issuing webhook for one company: https://<app>/api/spend/stripe-webhook/<tenant id>
// Events used:
//   issuing_authorization.request  - real-time: we must answer within about 2 seconds. We check the card's
//                                    limits, allowed categories and its spend policy (spend.issuing_decide) and
//                                    reply 200 with {"approved": true|false} and a Stripe-Version header.
//                                    If we time out, Stripe falls back to the account's default (unverified
//                                    for each account: check "Authorization defaults" in the Stripe dashboard).
//   issuing_transaction.created    - the settled charge or refund becomes a card transaction to review,
//                                    match to a receipt and post (spend.card_transactions, status 'open').
//   issuing_card.updated           - acknowledged only; our card status is changed from Get-ly.
// Nothing is accepted without a valid Stripe-Signature made with the endpoint's whsec_ secret (in Vault).

export const config = { api: { bodyParser: false } };

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const MAX_BODY = 512 * 1024;
// The API version we read objects as. Unverified against a live account; Stripe sends events in the
// endpoint's version, which the company picks when it adds the endpoint.
const STRIPE_VERSION = '2024-06-20';

async function rawBody(req: NextApiRequest): Promise<Buffer> {
  const chunks: Buffer[] = [];
  let size = 0;
  for await (const chunk of req) {
    const b = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
    size += b.length;
    if (size > MAX_BODY) throw new Error('too large');
    chunks.push(b);
  }
  return Buffer.concat(chunks);
}

const serverKey = () => {
  const key = process.env.EINVOICE_SERVER_KEY || '';
  return key.length >= 32 ? key : '';
};

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).send('Use POST'); }
  const tenant = String(req.query.tenant || '');
  const key = serverKey();
  if (!UUID.test(tenant)) return res.status(404).send('Not found');
  if (!key) return res.status(503).send('Not set up');

  let raw: Buffer;
  try { raw = await rawBody(req); } catch { return res.status(413).send('Too large'); }

  const db = userClient(''); // public wrappers (migration 156): anon has no access to the spend schema
  const { data: secret, error: secretError } = await db.rpc('spend_issuing_webhook_secret', { p_key: key, p_tenant: tenant });
  if (secretError) return res.status(502).send('Try again');
  if (!secret) return res.status(404).send('Not found');

  const sig = req.headers['stripe-signature'];
  if (!verifyStripeSignature(raw, Array.isArray(sig) ? sig[0] : sig, String(secret))) return res.status(400).send('Bad signature');

  let event: any;
  try { event = JSON.parse(raw.toString('utf8')); } catch { return res.status(400).send('Not JSON'); }
  const obj = event?.data?.object;

  if (event?.type === 'issuing_authorization.request') {
    const facts = authorizationFacts(obj);
    const { data, error } = await db.rpc('spend_issuing_decide', { p_key: key, p_tenant: tenant, p_data: facts });
    // If our own check fails we decline: a card should never spend without the policy check
    const approved = !error && data?.approved === true;
    res.setHeader('Stripe-Version', STRIPE_VERSION);
    res.setHeader('Content-Type', 'application/json');
    return res.status(200).send(JSON.stringify({ approved }));
  }

  if (event?.type === 'issuing_transaction.created') {
    const { error } = await db.rpc('spend_issuing_record_txn', { p_key: key, p_tenant: tenant, p_data: transactionFacts(obj) });
    if (error) return res.status(500).send('Try again');  // Stripe retries
    return res.status(200).json({ received: true });
  }

  return res.status(200).json({ received: true, ignored: event?.type || 'unknown' });
}
