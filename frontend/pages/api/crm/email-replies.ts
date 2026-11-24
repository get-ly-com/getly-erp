import type { NextApiRequest, NextApiResponse } from 'next';
import { createClient } from '@supabase/supabase-js';
import { linkToken } from '@/lib/accountLinks';
import { Awaiting, findReplies, freshToken } from '@/lib/crmReplies';
import { RouteError, limit, sendError, signedIn, subOf } from '@/lib/serverDb';
import { noStore } from '@/lib/serverRpc';
import { sameSecret, serverKey } from '@/lib/waServer';

// POST /api/crm/email-replies (migration 872)
// Looks in connected Gmail / Outlook mailboxes for replies to CRM emails. A reply is recorded on the
// email, put on the timeline, and stops the contact's sequences.
//   * Signed in, { tenant }: checks my own mailboxes now.
//   * pg_cron via crm.email_reply_kick() with X-Einvoice-Key: checks every mailbox that is due.
// Both skip mailboxes connected without a read scope and say so in "missing".

export const config = { maxDuration: 60 };

type Mailbox = { provider: 'gmail' | 'outlook'; email: string; can_read: boolean };

const crmOf = (db: any) => db.schema('crm');

async function rpc(db: any, name: string, args: Record<string, unknown>) {
  const { data, error } = await crmOf(db).rpc(name, args);
  if (error) throw new RouteError(error.message || 'That didn’t work', error.code === '42501' ? 403 : 400);
  return data;
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  noStore(res);
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
  const key = serverKey();
  const given = String(req.headers['x-einvoice-key'] || '');

  try {
    // ---- Background check ----
    if (given) {
      if (!key || !sameSecret(given, key)) return res.status(403).json({ error: 'Not allowed' });
      const srv = createClient(process.env.NEXT_PUBLIC_SUPABASE_URL!, process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!, { auth: { persistSession: false } });
      const due: any[] = (await rpc(srv, 'email_reply_srv_due', { p_key: key, p_limit: 20 })) || [];
      let replies = 0;
      for (const box of due) {
        let found = 0; let problem: string | null = null;
        try {
          const { token, refreshed } = await freshToken(box.provider, box.tokens, box.expires_at, box.scopes);
          if (refreshed) {
            await rpc(srv, 'email_reply_srv_save_tokens', { p_key: key, p_tenant: box.tenant, p_user: box.user, p_provider: box.provider,
              p_tokens: refreshed.tokens, p_expires_at: refreshed.expires_at });
          }
          for (const hit of await findReplies(box.provider, token, box.emails as Awaiting[])) {
            const added = await rpc(srv, 'email_reply_srv_found', { p_key: key, p_tenant: box.tenant, p_user: box.user, p_email: hit.email_id,
              p_source: box.provider, p_external: hit.external_id, p_at: hit.at, p_subject: hit.subject });
            if (added) found += 1;
          }
        } catch (err: any) {
          problem = String(err?.message || 'The mailbox check failed').slice(0, 300);
        }
        replies += found;
        await rpc(srv, 'email_reply_srv_polled', { p_key: key, p_tenant: box.tenant, p_user: box.user, p_provider: box.provider, p_found: found, p_error: problem }).catch(() => null);
      }
      return res.status(200).json({ mailboxes: due.length, replies });
    }

    // ---- Signed in: my own mailboxes ----
    const { token, tenant, db } = signedIn(req);
    limit(`crm-replies:${subOf(token)}`, 6);
    const targets = await rpc(db, 'email_reply_targets', { p_tenant: tenant });
    const mailboxes: Mailbox[] = targets.mailboxes || [];
    const missing = mailboxes.filter((m) => !m.can_read).map((m) => m.provider);
    const readable = mailboxes.filter((m) => m.can_read);
    const emails: Awaiting[] = targets.emails || [];
    if (!targets.detect) return res.status(200).json({ checked: 0, replies: 0, missing, connected: mailboxes.length, off: true });

    let replies = 0;
    const errors: string[] = [];
    for (const box of readable) {
      let found = 0; let problem: string | null = null;
      try {
        if (emails.length) {
          const { token: access } = await linkToken(db, tenant, box.provider);
          for (const hit of await findReplies(box.provider, access, emails)) {
            const r = await rpc(db, 'email_reply_found', { p_tenant: tenant, p_email: hit.email_id, p_source: box.provider,
              p_external: hit.external_id, p_at: hit.at, p_subject: hit.subject });
            if (r?.added) found += 1;
          }
        }
      } catch (err: any) {
        problem = String(err?.message || 'The mailbox check failed').slice(0, 300);
        errors.push(problem);
      }
      replies += found;
      await rpc(db, 'email_reply_polled', { p_tenant: tenant, p_provider: box.provider, p_found: found, p_error: problem }).catch(() => null);
    }
    res.status(200).json({ checked: readable.length, replies, missing, connected: mailboxes.length, waiting: emails.length, errors });
  } catch (err) {
    sendError(res, err);
  }
}
