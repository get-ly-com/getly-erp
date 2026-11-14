import type { NextApiRequest, NextApiResponse } from 'next';
import { appOrigin } from '@/lib/serverDb';
import { serverRpc } from '@/lib/serverRpc';
import { serverKey, validTwilioSignature } from '@/lib/smsServer';

// Twilio's webhook for one company's texts (form-encoded POST, signed with X-Twilio-Signature):
//   * status callbacks for campaign texts (delivered, undelivered, failed)
//   * incoming messages on the number: STOP-style replies opt out, START opts back in
// Nothing is accepted without a valid signature made with the company's own auth token.
// Set this URL as the number's "A message comes in" webhook in Twilio.

export const config = { api: { bodyParser: false } };

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const MAX_BODY = 64 * 1024;

async function rawBody(req: NextApiRequest): Promise<string> {
  const chunks: Buffer[] = [];
  let size = 0;
  for await (const chunk of req) {
    const b = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
    size += b.length;
    if (size > MAX_BODY) throw new Error('too large');
    chunks.push(b);
  }
  return Buffer.concat(chunks).toString('utf8');
}

type Context = { account_sid: string | null; token: string | null } | null;

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  const tenant = String(req.query.tenant || '');
  const key = serverKey();
  if (!UUID.test(tenant)) return res.status(404).send('Not found');
  if (!key) return res.status(503).send('Not set up');
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).send('Use POST'); }

  let raw: string;
  try { raw = await rawBody(req); } catch { return res.status(413).send('Too large'); }
  const params: Record<string, string> = {};
  new URLSearchParams(raw).forEach((value, name) => { params[name] = value; });

  const ctx = await serverRpc<Context>('sms_srv_webhook_context', { p_key: key, p_tenant: tenant });
  if (!ctx.ok) return res.status(502).send('Try again');
  if (!ctx.data?.token) return res.status(404).send('Not found');

  const url = `${appOrigin(req)}${req.url || ''}`;
  const signature = req.headers['x-twilio-signature'];
  if (!validTwilioSignature(url, params, Array.isArray(signature) ? signature[0] : signature, ctx.data.token)) {
    return res.status(403).send('Bad signature');
  }

  const saved = await serverRpc('sms_srv_webhook', { p_key: key, p_tenant: tenant, p_params: params });
  // A 5xx makes Twilio retry; repeats are safe because inbound message ids are kept
  if (!saved.ok) return res.status(502).send('Try again');
  // An empty TwiML answer: no automatic reply from us (Twilio's own STOP handling sends its confirmation)
  res.setHeader('Content-Type', 'text/xml');
  return res.status(200).send('<?xml version="1.0" encoding="UTF-8"?><Response></Response>');
}
