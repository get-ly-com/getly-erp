// Server only. Sends the app's email over SMTP (Gmail by default) instead of the Resend API.
// The database's 14 senders still build Resend-shaped messages and post them to /api/mail/*; these
// routes accept exactly that shape, so the database only had to change its base URL.
import { timingSafeEqual } from 'crypto';
import type { NextApiRequest } from 'next';
import nodemailer, { type Transporter } from 'nodemailer';

const MIN_KEY = 32;
const MAX_BATCH = 100;
const BATCH_PARALLEL = 4;

export type RelayMessage = {
  from?: string; to?: string | string[]; cc?: string | string[]; bcc?: string | string[];
  subject?: string; text?: string; html?: string; reply_to?: string | string[];
  headers?: Record<string, string>;
  attachments?: { filename?: string; content?: string; path?: string; content_type?: string }[];
};

export class RelayError extends Error {
  constructor(public status: number, message: string) { super(message); }
}

// The bearer token the database sends (Vault secret resend_api_key holds the same value)
export const relayAuthorized = (req: NextApiRequest): boolean => {
  const key = process.env.MAIL_RELAY_KEY || '';
  const got = String(req.headers.authorization || '').replace(/^Bearer\s+/i, '');
  if (key.length < MIN_KEY || got.length !== key.length) return false;
  return timingSafeEqual(Buffer.from(got), Buffer.from(key));
};

let cached: Transporter | null = null;

const smtpUser = () => process.env.SMTP_USER || '';

export const transporter = (): Transporter => {
  if (cached) return cached;
  const user = smtpUser();
  const pass = process.env.SMTP_PASS || '';
  if (!user || !pass) throw new RelayError(503, 'SMTP is not set up on this server (SMTP_USER and SMTP_PASS)');
  const port = Number(process.env.SMTP_PORT || 465);
  cached = nodemailer.createTransport({
    host: process.env.SMTP_HOST || 'smtp.gmail.com',
    port,
    secure: port === 465,
    auth: { user, pass },
    pool: true,
    maxConnections: BATCH_PARALLEL
  });
  return cached;
};

const list = (v?: string | string[]) => (v == null ? undefined : Array.isArray(v) ? v : [v]);

// Gmail only sends as the signed-in account (or its verified aliases), so the address part of "from" is
// replaced by SMTP_FROM or the SMTP user, while the display name (the company's name) is kept.
const fromHeader = (from?: string): string => {
  const address = process.env.SMTP_FROM || smtpUser();
  const name = (from || '').match(/^\s*"?([^"<]*?)"?\s*</)?.[1]?.trim();
  return name ? `"${name.replace(/"/g, '').slice(0, 80)}" <${address}>` : address;
};

const validate = (m: RelayMessage): void => {
  if (!m || typeof m !== 'object') throw new RelayError(422, 'Message must be an object');
  if (!list(m.to)?.length) throw new RelayError(422, 'Missing "to"');
  if (!m.subject) throw new RelayError(422, 'Missing "subject"');
  if (!m.text && !m.html) throw new RelayError(422, 'Missing "text" or "html"');
};

const smtpStatus = (err: any): number => {
  const code = Number(err?.responseCode);
  if (err?.code === 'EAUTH' || code === 535) return 401;
  if (code === 550 || code === 553) return 422;
  if (code === 421 || code === 450 || code === 451 || code === 452 || code === 454) return 429;
  return 502;
};

export const sendOne = async (m: RelayMessage): Promise<{ id: string }> => {
  validate(m);
  try {
    const info = await transporter().sendMail({
      from: fromHeader(m.from),
      to: list(m.to), cc: list(m.cc), bcc: list(m.bcc),
      replyTo: list(m.reply_to),
      subject: m.subject, text: m.text, html: m.html,
      headers: m.headers,
      attachments: (m.attachments || []).map((a) => a.path
        ? { filename: a.filename, path: a.path, contentType: a.content_type }
        : { filename: a.filename, content: a.content || '', encoding: 'base64', contentType: a.content_type })
    });
    return { id: String(info.messageId || '').replace(/^<|>$/g, '') };
  } catch (err: any) {
    if (err instanceof RelayError) throw err;
    throw new RelayError(smtpStatus(err), err?.response || err?.message || 'SMTP send failed');
  }
};

// Resend's batch answers { data: [{ id }, ...] } in the same order; a failed item gets a null id
export const sendBatch = async (messages: RelayMessage[]): Promise<{ data: ({ id: string } | { id: null; error: string })[] }> => {
  if (!Array.isArray(messages) || messages.length === 0) throw new RelayError(422, 'Batch must be a non-empty array');
  if (messages.length > MAX_BATCH) throw new RelayError(422, `Batch is limited to ${MAX_BATCH} emails`);
  const data: ({ id: string } | { id: null; error: string })[] = new Array(messages.length);
  let next = 0;
  const worker = async () => {
    while (next < messages.length) {
      const i = next++;
      try { data[i] = await sendOne(messages[i]); } catch (err: any) { data[i] = { id: null, error: String(err?.message || err) }; }
    }
  };
  await Promise.all(Array.from({ length: Math.min(BATCH_PARALLEL, messages.length) }, worker));
  return { data };
};

// For the daily key check and the status page: does the SMTP login still work?
export const verifyLogin = async (): Promise<void> => {
  try {
    await transporter().verify();
  } catch (err: any) {
    if (err instanceof RelayError) throw err;
    throw new RelayError(smtpStatus(err), err?.response || err?.message || 'SMTP login failed');
  }
};
