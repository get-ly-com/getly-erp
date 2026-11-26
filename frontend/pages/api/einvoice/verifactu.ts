import type { NextApiRequest, NextApiResponse } from 'next';
import { selfTest } from '@/lib/einvoiceDirect/verifactu';
import { context, runDirect, vfCert } from '@/lib/einvoiceDirect/run';
import { handle, HttpError, isUuid, srv, userClient } from '@/lib/zatca/server';

// Spain AEAT VERI*FACTU, one action per call (sending itself lives in lib/einvoiceDirect/run.ts, shared with the queue):
//   check        load the company's certificate (PKCS#12 + password), run the AEAT's own hash examples
//   send         send one invoice as an issue record (F1, or F2 simplified)
//   send_credit  send a credit note as a corrective record (R1, or R5 for a simplified invoice) against an accepted invoice
// Cancellation records (RegistroAnulacion) are built by lib/einvoiceDirect/verifactu.ts buildAnulacion.

export const config = { maxDuration: 60 };

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const { tenant, action, invoice_id, credit_note_id } = req.body || {};
  if (!isUuid(tenant)) throw new HttpError(400, 'Choose a company first');
  const db = userClient(req);
  const ctx = await context(db, tenant, 'verifactu');
  const s = ctx.profile.settings || {};
  selfTest();

  if (action === 'check') {
    if (!s.nif || !/^[A-Z0-9]{9}$/.test(s.nif)) throw new HttpError(400, 'Add the company’s NIF (9 letters or digits)');
    if (!ctx.is_demo) vfCert(ctx);
    await srv(db, 'srv_direct_setup', { p_tenant: tenant, p_scheme: 'verifactu', p_data: { status: 'ready', check: { ok: true, step: 'check', message: ctx.is_demo ? 'Demo company: nothing is sent to the AEAT.' : 'Certificate loaded and hash checks passed.', at: new Date().toISOString() } } });
    res.json({ ok: true, demo: ctx.is_demo });
    return;
  }
  if (action === 'send') {
    if (!isUuid(invoice_id)) throw new HttpError(400, 'Choose an invoice');
    res.json(await runDirect(db, tenant, 'verifactu', invoice_id, null, ctx));
    return;
  }
  if (action === 'send_credit') {
    if (!isUuid(invoice_id) || !isUuid(credit_note_id)) throw new HttpError(400, 'Choose a credit note');
    res.json(await runDirect(db, tenant, 'verifactu', invoice_id, credit_note_id, ctx));
    return;
  }
  throw new HttpError(400, 'Unknown action');
});
