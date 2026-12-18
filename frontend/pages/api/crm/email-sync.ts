import type { NextApiRequest, NextApiResponse } from 'next';
import { createClient } from '@supabase/supabase-js';
import { linkToken } from '@/lib/accountLinks';
import { fetchRecent } from '@/lib/crmEmailSync';
import { freshToken } from '@/lib/crmReplies';
import { RouteError, limit, sendError, signedIn, subOf } from '@/lib/serverDb';
import { noStore } from '@/lib/serverRpc';
import { sameSecret, serverKey } from '@/lib/waServer';
import { wakeKey } from '@/lib/serverKeys';

// POST /api/crm/email-sync (migration 8450)
// Logs email between staff and known CRM contacts on the contact's timeline. Only when the company has
// turned it on, and never for people who opted out (the database checks both).
//   * Signed in, { tenant }: syncs my own mailboxes now (recorded with the server key, crm.email_sync_srv_record).
//   * pg_cron via crm.email_sync_kick() with X-Einvoice-Key: syncs every mailbox that is due.
// Mailboxes connected without a read scope are skipped and listed in "missing".

export const config = { maxDuration: 60 };

type Provider = 'gmail' | 'outlook';
type Mailbox = { provider: Provider; email: string; scopes: string | null; can_read: boolean; since: string | null };

const crmOf = (db: any) => db.schema('crm');
const problemOf = (err: any) => String(err?.message || 'The mailbox sync failed').slice(0, 300);

async function rpc(db: any, name: string, args: Record<string, unknown>) {
  const { data, error } = await crmOf(db).rpc(name, args);
  if (error) throw new RouteError(error.message || 'That didn’t work', error.code === '42501' ? 403 : 400);
  return data;
}

const anonClient = () => createClient(process.env.NEXT_PUBLIC_SUPABASE_URL!, process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!, { auth: { persistSession: false } });

async function background(res: NextApiResponse, key: string) {
  const srv = anonClient();
  const due: any[] = (await rpc(srv, 'email_sync_srv_due', { p_key: key, p_limit: 10 })) || [];
  let logged = 0;
  for (const box of due) {
    let added = 0; let problem: string | null = null; let until: string | null = null;
    try {
      const { token, refreshed } = await freshToken(box.provider, box.tokens, box.expires_at, box.scopes);
      if (refreshed) {
        await rpc(srv, 'email_reply_srv_save_tokens', { p_key: key, p_tenant: box.tenant, p_user: box.user, p_provider: box.provider,
          p_tokens: refreshed.tokens, p_expires_at: refreshed.expires_at });
      }
      const got = await fetchRecent(box.provider, token, box.mailbox, box.since, box.scopes);
      until = got.until;
      if (got.messages.length) {
        added = Number(await rpc(srv, 'email_sync_srv_record', { p_key: key, p_tenant: box.tenant, p_user: box.user,
          p_provider: box.provider, p_messages: got.messages })) || 0;
      }
    } catch (err: any) {
      problem = problemOf(err);
    }
    logged += added;
    await rpc(srv, 'email_sync_srv_polled', { p_key: key, p_tenant: box.tenant, p_user: box.user, p_provider: box.provider,
      p_logged: added, p_error: problem, p_until: until }).catch(() => null);
  }
  return res.status(200).json({ mailboxes: due.length, logged });
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  noStore(res);
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
  const key = serverKey('messaging');
  const given = String(req.headers['x-einvoice-key'] || '');

  try {
    // ---- Background sync ----
    if (given) {
      if (!key || !sameSecret(given, wakeKey())) return res.status(403).json({ error: 'Not allowed' });
      return await background(res, key);
    }

    // ---- Signed in: my own mailboxes ----
    const { token, tenant, db } = signedIn(req);
    limit(`crm-email-sync:${subOf(token)}`, 4);
    if (!key) throw new RouteError('Email sync isn’t set up on this server yet', 503);
    // Runs with the caller's token: the database checks the token and membership and says who the caller is
    const targets = await rpc(db, 'email_sync_targets', { p_tenant: tenant });
    const user = String(targets?.user || '');
    if (!user) throw new RouteError('Sign in first', 401);
    const mailboxes: Mailbox[] = Array.isArray(targets?.mailboxes) ? targets.mailboxes : [];
    const missing = mailboxes.filter((m) => !m.can_read).map((m) => m.provider);
    if (!targets?.enabled) return res.status(200).json({ checked: 0, logged: 0, missing, off: true });
    if (targets.opted_out) return res.status(200).json({ checked: 0, logged: 0, missing, opted_out: true });

    const readable = mailboxes.filter((m) => m.can_read && (m.provider === 'gmail' || m.provider === 'outlook'));
    let logged = 0;
    const errors: string[] = [];
    for (const box of readable) {
      let added = 0; let problem: string | null = null; let until: string | null = null;
      try {
        const { token: access } = await linkToken(db, tenant, box.provider);
        const got = await fetchRecent(box.provider, access, box.email, box.since, box.scopes);
        until = got.until;
        if (got.messages.length) {
          // Recorded with the server key only: the messages came from the provider, never from the browser
          added = Number(await rpc(anonClient(), 'email_sync_srv_record', { p_key: key, p_tenant: tenant, p_user: user,
            p_provider: box.provider, p_messages: got.messages })) || 0;
        }
      } catch (err: any) {
        problem = problemOf(err);
        errors.push(problem);
      }
      logged += added;
      await rpc(db, 'email_sync_polled', { p_tenant: tenant, p_provider: box.provider, p_logged: added, p_error: problem, p_until: until }).catch(() => null);
    }
    res.status(200).json({ checked: readable.length, logged, missing, errors });
  } catch (err) {
    sendError(res, err);
  }
}
