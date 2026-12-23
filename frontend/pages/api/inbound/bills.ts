import { assertPublic } from '@/lib/publicAddress';
import type { NextApiRequest, NextApiResponse } from 'next';
import { timingSafeEqual } from 'crypto';
import { fileInbound, findInbox, inboxServer } from '@/lib/billRead';

// Inbound email webhook: each company forwards bills to bills+<token>@<BILL_INBOUND_DOMAIN> (token from the
// bill inbox page). Works with Postmark inbound JSON (Attachments[].Content base64) and Resend inbound
// (data.attachments[] with content or download_url). Every PDF/JPEG/PNG attachment becomes a draft in the
// review queue, read by Claude. Protected by BILL_INBOUND_SECRET, sent as ?key=, Basic auth password or
// the x-inbound-secret header. Off unless BILL_INBOUND_SECRET and SERVER_KEY_AUTOMATIONS are set.

export const config = { api: { bodyParser: { sizeLimit: '30mb' } }, maxDuration: 300 };

const same = (a: string, b: string) => {
  const x = Buffer.from(a || ''); const y = Buffer.from(b || '');
  return x.length > 0 && x.length === y.length && timingSafeEqual(x, y);
};

const secretOf = (req: NextApiRequest) => {
  const q = String(req.query.key || '');
  if (q) return q;
  const h = req.headers['x-inbound-secret'];
  if (h) return String(Array.isArray(h) ? h[0] : h);
  const auth = String(req.headers.authorization || '');
  if (auth.startsWith('Basic ')) return Buffer.from(auth.slice(6), 'base64').toString('utf8').split(':').slice(1).join(':');
  return '';
};

// bills+<token>@anything or <token>@<BILL_INBOUND_DOMAIN>
export const tokenFrom = (addresses: string[]) => {
  for (const raw of addresses) {
    const m = String(raw).toLowerCase().match(/([a-z0-9._+-]+)@([a-z0-9.-]+)/);
    if (!m) continue;
    const plus = m[1].match(/\+([a-z0-9]{12,40})$/);
    if (plus) return plus[1];
    const domain = (process.env.BILL_INBOUND_DOMAIN || '').toLowerCase();
    if (domain && m[2] === domain && /^[a-z0-9]{12,40}$/.test(m[1])) return m[1];
  }
  return '';
};

type Att = { name: string; content?: string; url?: string };

export function parse(body: any): { id: string; to: string[]; from: string; attachments: Att[] } {
  if (body?.data && (body.type === 'email.received' || body.data.attachments)) {
    const d = body.data;
    const to = ([] as string[]).concat(d.to || [], d.cc || []).map(String);
    return { id: String(d.email_id || d.message_id || ''), to, from: String(d.from || ''), attachments: (d.attachments || []).map((a: any) => ({ name: a.filename || a.name || 'bill', content: a.content, url: a.download_url || a.url })) };
  }
  const to = ([] as string[]).concat(
    body?.OriginalRecipient || [], (body?.ToFull || []).map((t: any) => t.Email), (body?.CcFull || []).map((t: any) => t.Email), body?.To ? String(body.To).split(',') : []
  ).map(String);
  return { id: String(body?.MessageID || ''), to, from: String(body?.FromFull?.Email || body?.From || ''), attachments: (body?.Attachments || []).map((a: any) => ({ name: a.Name || 'bill', content: a.Content })) };
}

async function bytesOf(a: Att): Promise<Buffer | null> {
  if (a.content) return Buffer.from(a.content, 'base64');
  if (a.url && /^https:\/\//.test(a.url)) {
    // Only public hosts: never let an attachment link reach internal addresses (security review 2026-11-25)
    try { await assertPublic(new URL(a.url)); } catch { return null; }
    const headers: Record<string, string> = {};
    if (process.env.RESEND_API_KEY && /(^|\.)resend\.(com|dev)$/.test(new URL(a.url).hostname)) headers.Authorization = `Bearer ${process.env.RESEND_API_KEY}`;
    const r = await fetch(a.url, { headers, signal: AbortSignal.timeout(20000) }).catch(() => null);
    if (r?.ok) return Buffer.from(await r.arrayBuffer());
  }
  return null;
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
  const secret = process.env.BILL_INBOUND_SECRET || '';
  const server = inboxServer();
  if (secret.length < 16 || !server) return res.status(503).json({ error: 'Inbound email is not set up' });
  if (!same(secretOf(req), secret)) return res.status(401).json({ error: 'Bad secret' });

  const mail = parse(req.body);
  const token = tokenFrom(mail.to);
  // 200 on unknown addresses so the mail provider doesn't retry forever
  if (!token) return res.status(200).json({ ok: true, filed: 0, note: 'no inbox address' });
  let tenant: string | null;
  try { tenant = await findInbox(server, { token }); } catch { return res.status(502).json({ error: 'Try again' }); }
  if (!tenant) return res.status(200).json({ ok: true, filed: 0, note: 'unknown inbox' });

  const ids: string[] = [];
  let skipped = 0;
  for (const a of mail.attachments.slice(0, 10)) {
    try {
      const bytes = await bytesOf(a);
      if (!bytes) { skipped++; continue; }
      const r = await fileInbound(server, tenant, { name: a.name, bytes }, 'email', mail.from, mail.id);
      if (r.id) ids.push(r.id); else skipped++;
    } catch {
      return res.status(502).json({ error: 'Try again' });
    }
  }
  return res.status(200).json({ ok: true, filed: ids.length, skipped });
}
