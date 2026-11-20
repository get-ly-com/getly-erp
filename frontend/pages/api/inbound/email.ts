import type { NextApiRequest, NextApiResponse } from 'next';
import { createClient } from '@supabase/supabase-js';

// Shared inbox webhook: POST /api/inbound/email?token=<company token from Chat > Email > Settings>.
// Accepts Postmark inbound JSON, Resend inbound (type email.received) and a plain JSON shape:
//   { from, from_name, to, subject, text, html, message_id, in_reply_to, references }
// The per-company token is the authentication; chat.email_receive checks it and files the email,
// threading it by Message-ID / In-Reply-To / References, then by subject and sender.

export const config = { api: { bodyParser: { sizeLimit: '10mb' } } };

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
  return res.status(200).json(data);
}
