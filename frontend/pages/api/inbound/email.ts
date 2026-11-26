import type { NextApiRequest, NextApiResponse } from 'next';
import { createClient } from '@supabase/supabase-js';
import { overLimit } from '@/lib/serverDb';

// Shared inbox webhook: POST /api/inbound/email?token=<company token from Chat > Email > Settings>.
// Accepts Postmark inbound JSON, Resend inbound (type email.received) and a plain JSON shape:
//   { from, from_name, to, subject, text, html, message_id, in_reply_to, references }
// The per-company token is the authentication; chat.email_receive checks it and files the email,
// threading it by Message-ID / In-Reply-To / References, then by subject and sender.

// 25 MB of attachments is about 34 MB once base64-encoded. (Hosting may cap request bodies lower.)
export const config = { api: { bodyParser: { sizeLimit: '36mb' } } };

const BUCKET = 'email-attachments';
const MAX_FILES = 10;
const MAX_FILE = 10 * 1024 * 1024;
const MAX_TOTAL = 25 * 1024 * 1024;

export type InboundFile = { name: string; type: string; bytes: Buffer | null; size: number };

// Postmark: Attachments[].Name/Content/ContentType/ContentLength. Resend and generic JSON: attachments[].filename/content/contentType.
// Content is base64. A file without content (e.g. a provider that only sends a link) is recorded as skipped.
export function parseAttachments(body: any): InboundFile[] {
  const raw: any[] = (body?.type === 'email.received' ? body?.data?.attachments : body?.Attachments ?? body?.attachments) || [];
  if (!Array.isArray(raw)) return [];
  return raw.slice(0, 50).map((a: any) => {
    const name = String(a?.Name ?? a?.filename ?? a?.name ?? 'attachment');
    const type = String(a?.ContentType ?? a?.contentType ?? a?.content_type ?? a?.type ?? '');
    const content = a?.Content ?? a?.content;
    const declared = Number(a?.ContentLength ?? a?.size ?? 0) || 0;
    if (typeof content !== 'string' || !content) return { name, type, bytes: null, size: declared };
    // Don't decode something that is clearly too big
    if (content.length > Math.ceil(MAX_FILE / 3) * 4 + 4096) return { name, type, bytes: null, size: Math.floor(content.length * 0.75) };
    const bytes = Buffer.from(content.replace(/^data:[^,]*,/, ''), 'base64');
    return { name, type, bytes, size: bytes.length };
  });
}

type Mail = { from: string; from_name: string; to: string; subject: string; text: string; html: string; message_id: string; in_reply_to: string; references: string };

const header = (headers: any, name: string): string => {
  const want = name.toLowerCase();
  if (Array.isArray(headers)) {
    const hit = headers.find((h: any) => String(h?.Name ?? h?.name ?? '').toLowerCase() === want);
    return hit ? String(hit.Value ?? hit.value ?? '') : '';
  }
  if (headers && typeof headers === 'object') {
    const key = Object.keys(headers).find((k) => k.toLowerCase() === want);
    const v = key ? headers[key] : '';
    return Array.isArray(v) ? String(v[0] ?? '') : String(v ?? '');
  }
  return '';
};

const list = (v: any): string => (Array.isArray(v) ? v.map((x) => (typeof x === 'string' ? x : x?.email || x?.Email || '')).join(', ') : String(v || ''));
const nameOf = (from: string) => (from.match(/^\s*"?([^"<]+?)"?\s*</)?.[1] || '').trim();

export function parseInbound(body: any): Mail {
  // Resend inbound
  if (body?.type === 'email.received' && body.data) {
    const d = body.data;
    const from = typeof d.from === 'string' ? d.from : d.from?.email || '';
    return {
      from, from_name: (typeof d.from === 'object' && d.from?.name) || nameOf(from), to: list(d.to), subject: String(d.subject || ''),
      text: String(d.text || ''), html: String(d.html || ''),
      message_id: String(d.message_id || header(d.headers, 'message-id')),
      in_reply_to: String(d.in_reply_to || header(d.headers, 'in-reply-to')),
      references: String(d.references || header(d.headers, 'references'))
    };
  }
  // Postmark inbound
  if (body?.FromFull || body?.TextBody !== undefined || body?.HtmlBody !== undefined) {
    return {
      from: String(body.FromFull?.Email || body.From || ''), from_name: String(body.FromFull?.Name || body.FromName || ''),
      to: String(body.OriginalRecipient || body.To || ''), subject: String(body.Subject || ''),
      text: String(body.TextBody || body.StrippedTextReply || ''), html: String(body.HtmlBody || ''),
      message_id: header(body.Headers, 'message-id') || (body.MessageID ? `<${body.MessageID}>` : ''),
      in_reply_to: header(body.Headers, 'in-reply-to'), references: header(body.Headers, 'references')
    };
  }
  // Generic JSON
  const from = String(body?.from?.email || body?.from || '');
  return {
    from, from_name: String(body?.from?.name || body?.from_name || nameOf(from)), to: list(body?.to), subject: String(body?.subject || ''),
    text: String(body?.text || body?.body || ''), html: String(body?.html || ''),
    message_id: String(body?.message_id || body?.messageId || header(body?.headers, 'message-id')),
    in_reply_to: String(body?.in_reply_to || body?.inReplyTo || header(body?.headers, 'in-reply-to')),
    references: String(body?.references || header(body?.headers, 'references'))
  };
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
  if (await overLimit(req, res, 'inbound-email', 600)) return;
  const token = String(req.query.token || req.headers['x-inbox-token'] || '');
  if (!/^[a-f0-9]{32,80}$/.test(token)) return res.status(401).json({ error: 'Unknown inbox' });
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const key = process.env.SUPABASE_SERVICE_ROLE_KEY || process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  if (!url || !key) return res.status(503).json({ error: 'Inbound email is not set up' });

  let body: any = req.body;
  if (typeof body === 'string') { try { body = JSON.parse(body); } catch { return res.status(400).json({ error: 'Send JSON' }); } }
  const mail = parseInbound(body || {});
  if (!mail.from) return res.status(400).json({ error: 'No sender' });

  const db = createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } });
  const { data, error } = await db.schema('chat').rpc('email_receive', { p_token: token, p_mail: mail });
  if (error) return res.status(502).json({ error: 'Try again' });
  if (data?.error === 'unknown inbox') return res.status(401).json({ error: 'Unknown inbox' });

  // Attachments: the database checks the limits and gives a path under this inbox's company for each file it keeps.
  // With the anon key, storage only accepts an object at exactly one of those paths, once.
  const files = parseAttachments(body || {});
  let attachments: any = undefined;
  if (files.length && data?.filed && data?.message) {
    const { data: slots, error: slotError } = await db.schema('chat').rpc('email_attachments_add', {
      p_token: token, p_message: data.message,
      // A file sent without content counts as empty, so it is recorded as skipped
      p_files: files.map((f) => ({ name: f.name, type: f.type, size: f.bytes ? f.size : (f.size > MAX_FILE ? f.size : 0) }))
    });
    if (slotError || !slots?.ok) attachments = { saved: 0, error: 'Attachments were not saved' };
    else {
      let saved = 0; let total = 0; const failed: string[] = [];
      for (const slot of slots.files as any[]) {
        const f = files[slot.index];
        if (!slot.path || !f?.bytes || saved >= MAX_FILES || f.size > MAX_FILE || total + f.size > MAX_TOTAL) continue;
        const { error: upError } = await db.storage.from(BUCKET).upload(slot.path, f.bytes, { contentType: f.type || 'application/octet-stream', upsert: false });
        if (upError) failed.push(f.name); else { saved += 1; total += f.size; }
      }
      attachments = { saved, skipped: (slots.files as any[]).filter((x) => x.skipped).length, failed: failed.length };
    }
  }
  return res.status(200).json(attachments ? { ...data, attachments } : data);
}
