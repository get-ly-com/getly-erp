import type { NextApiRequest, NextApiResponse } from 'next';
import crypto from 'crypto';
import { GC_SANDBOX, gcAccounts, gcConfigured, gcInstitutions, gcLines, gcStart, ledger } from '@/lib/gocardlessBank';
import { RouteError, appOrigin, limit, sendError, signedIn, subOf } from '@/lib/serverDb';

// POST /api/banking/gocardless/<action> { tenant, ... } — EU and UK bank feeds into the same
// bank-matching review queue as Plaid and file imports (accounting.ingest_feed_transactions).
//   status                                   -> {configured, sandbox_institution}
//   institutions {country}                   -> banks in that country
//   start  {account_id, institution_id}      -> {connection_id, link} (the bank's consent screen)
//   finish {connection_id}                   -> after the bank sends the person back
//   sync   {connection_id}                   -> booked transactions since the last sync
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const id = (v: any, what: string) => { if (!UUID.test(String(v || ''))) throw new RouteError(`Choose ${what}`); return String(v); };

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  const action = String(req.query.action || '');
  let tenant = ''; let db: any = null; let connection = '';
  try {
    const signed = signedIn(req);
    tenant = signed.tenant; db = signed.db;
    const b = req.body || {};
    if (action === 'status') return res.json({ configured: gcConfigured(), sandbox_institution: GC_SANDBOX, env: ['GOCARDLESS_SECRET_ID', 'GOCARDLESS_SECRET_KEY'] });
    limit(`gc:${subOf(signed.token)}`, 20);

    if (action === 'institutions') {
      return res.json({ institutions: await gcInstitutions(String(b.country || '').toUpperCase()) });
    }
    if (action === 'start') {
      const account = id(b.account_id, 'the bank account in your books');
      const institution = String(b.institution_id || '');
      if (!/^[A-Z0-9_-]{3,100}$/i.test(institution)) throw new RouteError('Choose your bank');
      const conn = await ledger<string>(db, 'save_feed_connection', {
        p_tenant: tenant, p_account: account, p_provider: 'gocardless_bank_data', p_institution: String(b.institution_name || institution).slice(0, 120),
        p_item: null, p_external_account: null, p_mask: null
      });
      const redirect = `${appOrigin(req)}/dashboard/accounting/bank-feeds?gc=${conn}`;
      const started = await gcStart(institution, redirect, `${conn.slice(0, 8)}-${crypto.randomBytes(6).toString('hex')}`, Number(b.days) || 90);
      await ledger(db, 'save_feed_connection', {
        p_tenant: tenant, p_account: account, p_provider: 'gocardless_bank_data', p_institution: null, p_item: started.requisition, p_external_account: null, p_mask: null
      });
      return res.json({ connection_id: conn, link: started.link });
    }
    connection = id(b.connection_id, 'the bank feed');
    if (action === 'finish') {
      const pending = await ledger<any>(db, 'feed_pending_item', { p_tenant: tenant, p_connection: connection });
      if (pending.provider !== 'gocardless_bank_data' || !pending.item) throw new RouteError('This feed wasn’t started with GoCardless');
      const { accounts } = await gcAccounts(pending.item);
      const chosen = accounts.find((a) => a.id === b.external_account_id) || accounts[0];
      if (!chosen) throw new RouteError('The bank shared no accounts. Connect again and tick an account.');
      await ledger(db, 'save_feed_connection', {
        p_tenant: tenant, p_account: pending.account_id, p_provider: 'gocardless_bank_data', p_institution: null, p_item: null,
        p_external_account: chosen.id, p_mask: chosen.iban ? chosen.iban.slice(-4) : null
      });
      // For GoCardless the stored "token" is the bank account id; the app keys stay on the server
      await ledger(db, 'store_feed_token', { p_tenant: tenant, p_connection: connection, p_token: chosen.id });
      return res.json({ ok: true, account_name: chosen.name, accounts: accounts.length });
    }
    if (action === 'sync') {
      const ctx = await ledger<any>(db, 'feed_sync_context', { p_tenant: tenant, p_connection: connection });
      if (ctx.provider !== 'gocardless_bank_data') throw new RouteError('This isn’t a GoCardless feed');
      const lines = await gcLines(ctx.external_account_id || ctx.access_token, ctx.cursor);
      const newest = lines.reduce((m, l) => (l.date > m ? l.date : m), String(ctx.cursor || ''));
      const result = lines.length
        ? await ledger<any>(db, 'ingest_feed_transactions', { p_tenant: tenant, p_account: ctx.account_id, p_connection: connection, p_source: 'gocardless_bank_data', p_lines: lines })
        : { added: 0, skipped: 0, auto_posted: 0 };
      // Next time start a few days earlier; dedupe makes the overlap harmless
      const cursor = newest ? new Date(new Date(newest).getTime() - 5 * 86400000).toISOString().slice(0, 10) : null;
      await ledger(db, 'finish_feed_sync', { p_tenant: tenant, p_connection: connection, p_cursor: cursor, p_result: { received: lines.length, ...result }, p_error: null, p_reconnect: false });
      return res.json({ received: lines.length, ...result });
    }
    throw new RouteError('Unknown action', 404);
  } catch (err: any) {
    if (action === 'sync' && db && connection && (err?.status === 502 || err?.status === 409)) {
      await ledger(db, 'finish_feed_sync', { p_tenant: tenant, p_connection: connection, p_cursor: null, p_result: null, p_error: err.message, p_reconnect: err.status === 409 }).catch(() => null);
    }
    sendError(res, err);
  }
}
