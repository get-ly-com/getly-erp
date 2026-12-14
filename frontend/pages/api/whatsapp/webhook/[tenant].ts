import type { NextApiRequest, NextApiResponse } from 'next';
import { serverRpc } from '@/lib/serverRpc';
import { handleStaffMessages } from '@/lib/waStaff';
import { sameSecret, serverKey, validSignature } from '@/lib/waServer';

// Meta's WhatsApp webhook for one company's campaigns:
//   GET  ?hub.mode=subscribe&hub.verify_token=...&hub.challenge=...  -> echoes the challenge
//   POST signed with X-Hub-Signature-256 (HMAC-SHA256 of the raw body with the app secret).
// Delivery and read updates move campaign messages forward; STOP-style replies opt the number out.
// Nothing is accepted without a valid signature, so the company must save its app secret first.

export const config = { api: { bodyParser: false } };

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const MAX_BODY = 1024 * 1024;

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

type Context = { verify_token: string; phone_number_id: string | null; app_secret: string | null } | null;

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  const tenant = String(req.query.tenant || '');
  const key = serverKey('messaging');
  if (!UUID.test(tenant)) return res.status(404).send('Not found');
  if (!key) return res.status(503).send('Not set up');
  if (req.method !== 'GET' && req.method !== 'POST') { res.setHeader('Allow', 'GET, POST'); return res.status(405).send('Use GET or POST'); }

  const ctx = await serverRpc<Context>('wa_srv_webhook_context', { p_key: key, p_tenant: tenant });
  if (!ctx.ok) return res.status(502).send('Try again');
  if (!ctx.data) return res.status(404).send('Not found');

  if (req.method === 'GET') {
    const mode = String(req.query['hub.mode'] || '');
    const verify = String(req.query['hub.verify_token'] || '');
    const challenge = String(req.query['hub.challenge'] || '');
    if (mode === 'subscribe' && sameSecret(verify, ctx.data.verify_token) && /^[A-Za-z0-9_-]{1,200}$/.test(challenge)) {
      res.setHeader('Content-Type', 'text/plain');
      return res.status(200).send(challenge);
    }
    return res.status(403).send('Verification failed');
  }

  let raw: Buffer;
  try { raw = await rawBody(req); } catch { return res.status(413).send('Too large'); }
  const signature = req.headers['x-hub-signature-256'];
  if (!validSignature(raw, Array.isArray(signature) ? signature[0] : signature, ctx.data.app_secret || '')) {
    return res.status(401).send('Bad signature');
  }
  let payload: unknown;
  try { payload = JSON.parse(raw.toString('utf8')); } catch { return res.status(400).send('Not JSON'); }

  const saved = await serverRpc('wa_srv_webhook', { p_key: key, p_tenant: tenant, p_payload: payload });
  // A 5xx makes Meta retry later; repeats are safe because updates only move forwards and STOP ids are kept
  if (!saved.ok) return res.status(502).send('Try again');
  // Staff running jobs from WhatsApp (5440); customers' messages are left alone
  const staff = await handleStaffMessages(key, tenant, payload);
  return res.status(200).json({ ok: true, staff_replies: staff });
}
