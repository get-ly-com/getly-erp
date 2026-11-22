import type { NextApiRequest, NextApiResponse } from 'next';
import { cufeSelfTest } from '@/lib/dian/cufe';
import { context, dianPoll, dianSigner, runDirect } from '@/lib/einvoiceDirect/run';
import { handle, HttpError, isUuid, srv, userClient } from '@/lib/zatca/server';

// Colombia DIAN (software propio), one action per call (sending lives in lib/einvoiceDirect/run.ts, shared with the queue):
//   check        check the certificate and key belong together and the CUFE matches DIAN's worked example
//   send         build, sign and send one invoice (habilitación: SendTestSetAsync; production: SendBillSync)
//   send_credit  send a credit note (Nota Crédito, CUDE) against an invoice DIAN accepted
//   status       ask DIAN for the result of a test-set send (GetStatusZip)
// Demo companies never call DIAN. See lib/dian/* for the sources and what is not yet confirmed.

export const config = { maxDuration: 60 };

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const { tenant, action, invoice_id, credit_note_id, submission_id } = req.body || {};
  if (!isUuid(tenant)) throw new HttpError(400, 'Choose a company first');
  const db = userClient(req);
  const ctx = await context(db, tenant, 'dian');
  const s = ctx.profile.settings || {};
  cufeSelfTest();

  if (action === 'check') {
    if (!/^\d{5,15}$/.test(s.nit || '')) throw new HttpError(400, 'Add the company NIT (digits, without the check digit)');
    if (!ctx.is_demo) dianSigner(ctx);
    await srv(db, 'srv_direct_setup', { p_tenant: tenant, p_scheme: 'dian', p_data: { status: 'ready', check: { ok: true, step: 'check',
      message: ctx.is_demo ? 'Demo company: nothing is sent to DIAN.' : 'Certificate and key match; CUFE check passed.', at: new Date().toISOString() } } });
    res.json({ ok: true, demo: ctx.is_demo });
    return;
  }
  if (action === 'status') {
    if (!isUuid(submission_id)) throw new HttpError(400, 'Choose a sent invoice');
    res.json(await dianPoll(db, tenant, submission_id, ctx));
    return;
  }
  if (action === 'send') {
    if (!isUuid(invoice_id)) throw new HttpError(400, 'Choose an invoice');
    res.json(await runDirect(db, tenant, 'dian', invoice_id, null, ctx));
    return;
  }
  if (action === 'send_credit') {
    if (!isUuid(invoice_id) || !isUuid(credit_note_id)) throw new HttpError(400, 'Choose a credit note');
    res.json(await runDirect(db, tenant, 'dian', invoice_id, credit_note_id, ctx));
    return;
  }
  throw new HttpError(400, 'Unknown action');
});
