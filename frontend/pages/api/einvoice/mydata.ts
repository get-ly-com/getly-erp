import type { NextApiRequest, NextApiResponse } from 'next';
import { cancelInvoice, MdEnv, parseResponse, testConnection } from '@/lib/einvoiceDirect/mydata';
import { context, mdCreds, runDirect } from '@/lib/einvoiceDirect/run';
import { handle, HttpError, isUuid, srv, userClient } from '@/lib/zatca/server';

// Greece AADE myDATA (ERP channel), one action per call (sending lives in lib/einvoiceDirect/run.ts, shared with the queue):
//   check        call AADE with the company's user id and subscription key
//   send         send one invoice; keeps AADE's MARK, UID and QR link
//   send_credit  send a credit note (5.1, or 11.4 for retail) correlated to the accepted invoice's MARK
//   cancel       cancel an accepted document by its MARK (submission_id = the sent record)
// Demo companies never call AADE. See lib/einvoiceDirect/mydata.ts for sources and what is not yet confirmed.

export const config = { maxDuration: 60 };

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const { tenant, action, invoice_id, credit_note_id, submission_id } = req.body || {};
  if (!isUuid(tenant)) throw new HttpError(400, 'Choose a company first');
  const db = userClient(req);
  const ctx = await context(db, tenant, 'mydata');
  const s = ctx.profile.settings || {};
  const env = ctx.profile.environment as MdEnv;
  const check = (ok: boolean, message: string, status?: string) => srv(db, 'srv_direct_setup', { p_tenant: tenant, p_scheme: 'mydata',
    p_data: { ...(status ? { status } : {}), check: { ok, step: 'check', message, at: new Date().toISOString() } } });

  if (action === 'check') {
    if (!/^\d{9}$/.test(s.afm || '')) throw new HttpError(400, 'Add the company’s ΑΦΜ (9 digits)');
    if (ctx.is_demo) { await check(true, 'Demo company: nothing is sent to AADE.', 'ready'); res.json({ ok: true, demo: true }); return; }
    const { u, k } = mdCreds(ctx);
    const r = await testConnection(env, u, k);
    const ok = r.status === 200;
    await check(ok, ok ? 'AADE accepted the user name and subscription key.' : `AADE refused the connection (HTTP ${r.status}). Check the user name and subscription key, and that they are for the ${env === 'production' ? 'live' : 'test'} environment.`, ok ? 'ready' : undefined);
    res.json({ ok, status: r.status });
    return;
  }
  if (action === 'send') {
    if (!isUuid(invoice_id)) throw new HttpError(400, 'Choose an invoice');
    res.json(await runDirect(db, tenant, 'mydata', invoice_id, null, ctx));
    return;
  }
  if (action === 'send_credit') {
    if (!isUuid(invoice_id) || !isUuid(credit_note_id)) throw new HttpError(400, 'Choose a credit note');
    res.json(await runDirect(db, tenant, 'mydata', invoice_id, credit_note_id, ctx));
    return;
  }
  if (action === 'cancel') {
    if (!isUuid(submission_id)) throw new HttpError(400, 'Choose a sent invoice');
    const sub = await srv<{ id: string; scheme: string; status: string; official_id: string | null; environment: MdEnv }>(db, 'srv_direct_get', { p_tenant: tenant, p_id: submission_id });
    if (sub.scheme !== 'mydata') throw new HttpError(400, 'That record was not sent to myDATA');
    if (sub.status !== 'valid' || !sub.official_id) throw new HttpError(400, 'Only a document AADE accepted can be cancelled');
    if (ctx.is_demo) { await srv(db, 'srv_direct_result', { p_tenant: tenant, p_id: sub.id, p_data: { status: 'cancelled' } }); res.json({ status: 'cancelled', demo: true }); return; }
    const { u, k } = mdCreds(ctx);
    const r = await cancelInvoice(sub.environment, u, k, sub.official_id);
    const p = parseResponse(r.text);
    const ok = p.status === 'Success';
    await srv(db, 'srv_direct_result', { p_tenant: tenant, p_id: sub.id, p_data: ok
      ? { status: 'cancelled', receipt: { cancellation_mark: p.cancellationMark } }
      : { errors: p.errors.length ? p.errors : [{ code: String(r.status), message: 'AADE did not accept the cancellation' }] } });
    res.json({ status: ok ? 'cancelled' : 'rejected', errors: p.errors });
    return;
  }
  throw new HttpError(400, 'Unknown action');
});
