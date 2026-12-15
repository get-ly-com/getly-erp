import type { NextApiRequest, NextApiResponse } from 'next';
import { serverRpc } from '@/lib/serverRpc';
import { handleStaffMessages } from '@/lib/waStaff';
import { sameSecret, serverKey } from '@/lib/waServer';

// Waboom's webhook for one company's campaigns: POST /api/whatsapp/waboom/{tenant}?key={verify token}
// Waboom doesn't sign its calls, so the company's secret verify token in the URL is the check.
// Waboom forwards WhatsApp's own webhook data (entry[].changes[].value with statuses and messages),
// sometimes wrapped in another object; we find that part and hand it to the same handler Meta uses:
// delivery and read updates move campaign messages forward, STOP-style replies opt the number out.

export const config = { api: { bodyParser: { sizeLimit: '1mb' } } };

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

type Context = { verify_token: string | null; provider: string } | null;

// Find the first object with an "entry" array, up to 4 levels down (string JSON is unpacked too)
function findWhatsApp(v: unknown, depth = 0): any {
  if (depth > 4 || v == null) return null;
  if (typeof v === 'string') {
    if (depth === 0 || !v.trim().startsWith('{')) return null;
    try { return findWhatsApp(JSON.parse(v), depth + 1); } catch { return null; }
  }
  if (typeof v !== 'object') return null;
  if (Array.isArray((v as any).entry)) return v;
  // A bare change value: { statuses: [...] } or { messages: [...] }
  if (Array.isArray((v as any).statuses) || Array.isArray((v as any).messages)) return { entry: [{ changes: [{ value: v }] }] };
  for (const child of Object.values(v as object)) {
    const found = findWhatsApp(child, depth + 1);
    if (found) return found;
  }
  return null;
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  const tenant = String(req.query.tenant || '');
  const key = serverKey('messaging');
  if (!UUID.test(tenant)) return res.status(404).send('Not found');
  if (!key) return res.status(503).send('Not set up');
  if (req.method !== 'POST' && req.method !== 'GET') { res.setHeader('Allow', 'GET, POST'); return res.status(405).send('Use POST'); }

  const ctx = await serverRpc<Context>('wa_srv_webhook_context', { p_key: key, p_tenant: tenant });
  if (!ctx.ok) return res.status(502).send('Try again');
  if (!ctx.data || ctx.data.provider !== 'waboom') return res.status(404).send('Not found');
  const given = String(req.query.key || req.headers['x-waboom-key'] || '');
  if (!ctx.data.verify_token || !sameSecret(given, ctx.data.verify_token)) return res.status(403).send('Wrong key');

  // GET lets Waboom (or a person) check the URL works
  if (req.method === 'GET') return res.status(200).json({ ok: true });

  const payload = findWhatsApp(req.body);
  // Nothing we act on (e.g. a ping or a contact update): say OK so Waboom doesn't keep retrying
  if (!payload) return res.status(200).json({ ok: true, statuses: 0, opt_outs: 0 });

  const saved = await serverRpc<{ statuses: number; opt_outs: number }>('wa_srv_webhook', { p_key: key, p_tenant: tenant, p_payload: payload });
  if (!saved.ok) return res.status(502).send('Try again');
  // Staff running jobs from WhatsApp (5440); customers' messages are left alone
  const staff = await handleStaffMessages(key, tenant, payload);
  return res.status(200).json({ ok: true, staff_replies: staff, ...(saved.data || {}) });
}
