import type { NextApiRequest, NextApiResponse } from 'next';
import { sameSecret, validSignature } from '@/lib/waServer';
import { fileInbound, serviceDb } from '@/lib/billRead';

// Getly's own WhatsApp number for bills (behind BILL_CAPTURE_WHATSAPP=1). A person whose number a company
// manager has linked on the bill inbox page sends a photo or PDF; it lands in that company's review queue.
// Meta Cloud API webhook: GET verifies with WA_BILLS_VERIFY_TOKEN, POST is signed with WA_BILLS_APP_SECRET.
// Media is fetched with WA_BILLS_TOKEN. Needs SUPABASE_SERVICE_ROLE_KEY and ANTHROPIC_API_KEY too.

export const config = { api: { bodyParser: false }, maxDuration: 300 };
const GRAPH = 'https://graph.facebook.com/v21.0';

async function rawBody(req: NextApiRequest): Promise<Buffer> {
  const chunks: Buffer[] = []; let size = 0;
  for await (const chunk of req) {
    const b = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
    size += b.length; if (size > 1024 * 1024) throw new Error('too large');
    chunks.push(b);
  }
  return Buffer.concat(chunks);
}

async function media(id: string, token: string): Promise<Buffer | null> {
  const meta = await fetch(`${GRAPH}/${encodeURIComponent(id)}`, { headers: { Authorization: `Bearer ${token}` }, signal: AbortSignal.timeout(15000) }).catch(() => null);
  const url = meta?.ok ? (await meta.json())?.url : null;
  if (!url) return null;
  const file = await fetch(url, { headers: { Authorization: `Bearer ${token}` }, signal: AbortSignal.timeout(30000) }).catch(() => null);
  return file?.ok ? Buffer.from(await file.arrayBuffer()) : null;
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  const verify = process.env.WA_BILLS_VERIFY_TOKEN || '';
  const appSecret = process.env.WA_BILLS_APP_SECRET || '';
  const token = process.env.WA_BILLS_TOKEN || '';
  const db = serviceDb();
  if (process.env.BILL_CAPTURE_WHATSAPP !== '1' || !verify || !appSecret || !token || !db) return res.status(404).send('Not found');

  if (req.method === 'GET') {
    const challenge = String(req.query['hub.challenge'] || '');
    if (req.query['hub.mode'] === 'subscribe' && sameSecret(String(req.query['hub.verify_token'] || ''), verify) && /^[A-Za-z0-9_-]{1,200}$/.test(challenge)) {
      res.setHeader('Content-Type', 'text/plain');
      return res.status(200).send(challenge);
    }
    return res.status(403).send('Verification failed');
  }
  if (req.method !== 'POST') { res.setHeader('Allow', 'GET, POST'); return res.status(405).send('Use GET or POST'); }

  let raw: Buffer;
  try { raw = await rawBody(req); } catch { return res.status(413).send('Too large'); }
  const sig = req.headers['x-hub-signature-256'];
  if (!validSignature(raw, Array.isArray(sig) ? sig[0] : sig, appSecret)) return res.status(401).send('Bad signature');
  let payload: any;
  try { payload = JSON.parse(raw.toString('utf8')); } catch { return res.status(400).send('Not JSON'); }

  const messages: any[] = (payload?.entry || []).flatMap((e: any) => (e.changes || []).flatMap((c: any) => c.value?.messages || []));
  for (const m of messages.slice(0, 10)) {
    const item = m.type === 'image' ? m.image : m.type === 'document' ? m.document : null;
    if (!item?.id) continue;
    const { data: tenant } = await db.schema('accounting').rpc('bill_capture_srv_tenant_by_phone', { p_phone: String(m.from || '') });
    if (!tenant) continue;
    const bytes = await media(item.id, token);
    if (!bytes) continue;
    try {
      await fileInbound(db, tenant as string, { name: item.filename || `whatsapp-${m.id || 'photo'}.${m.type === 'image' ? 'jpg' : 'pdf'}`, bytes }, 'whatsapp', `+${m.from}`);
    } catch {
      return res.status(502).send('Try again');
    }
  }
  return res.status(200).json({ ok: true });
}
