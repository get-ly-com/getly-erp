import type { NextApiRequest, NextApiResponse } from 'next';
import { cufeSelfTest } from '@/lib/dian/cufe';
import { context, dianPoll, dianSigner, runDirect } from '@/lib/einvoiceDirect/run';
import { call as dianCall, envelope as dianEnvelope, parseRanges } from '@/lib/dian/soap';
import { handle, HttpError, isUuid, srv, userClient } from '@/lib/zatca/server';

// Colombia DIAN (software propio), one action per call (sending lives in lib/einvoiceDirect/run.ts, shared with the queue):
//   check        check the certificate and key belong together and the CUFE matches DIAN's worked example
//   send         build, sign and send one invoice (habilitación: SendTestSetAsync; production: SendBillSync)
//   send_credit  send a credit note (Nota Crédito, CUDE) against an invoice DIAN accepted
//   ranges       ask DIAN for the company's authorised numbering ranges (GetNumberingRange), keys left out
//   use_range    take one of them: its technical key goes into Vault, the range details go back to the screen
//   status       ask DIAN for the result of a test-set send (GetStatusZip)
// Demo companies never call DIAN. See lib/dian/* for the sources and what is not yet confirmed.

export const config = { maxDuration: 60 };

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const { tenant, action, invoice_id, credit_note_id, submission_id, resolution, prefix } = req.body || {};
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
  if (action === 'ranges' || action === 'use_range') {
    if (!/^\d{5,15}$/.test(s.nit || '')) throw new HttpError(400, 'Add the company NIT first');
    if (!s.software_id) throw new HttpError(400, 'Add the Software ID from the DIAN portal first');
    if (ctx.is_demo) { res.json({ demo: true, ranges: [] }); return; }
    if (ctx.profile.environment !== 'production') throw new HttpError(400, 'DIAN only lists numbering ranges in production. In habilitación use the test range DIAN shows with your test set.');
    const r = await dianCall('1', 'GetNumberingRange', dianEnvelope('1', 'GetNumberingRange',
      [['accountCode', s.nit], ['accountCodeT', String(s.provider_nit || s.nit).replace(/\D/g, '')], ['softwareCode', s.software_id]], dianSigner(ctx)));
    const out = parseRanges(r.text);
    if (r.status >= 400 && !out.ranges.length) throw new HttpError(502, `DIAN refused the request: ${out.fault || `HTTP ${r.status}`}`);
    if (action === 'ranges') { res.json({ code: out.code, description: out.description, ranges: out.ranges.map(({ technicalKey, ...x }) => ({ ...x, has_key: Boolean(technicalKey) })) }); return; }
    const pick = out.ranges.find((x) => x.resolution === String(resolution || '') && x.prefix === String(prefix ?? ''));
    if (!pick) throw new HttpError(404, 'DIAN no longer lists that range');
    if (!pick.technicalKey) throw new HttpError(502, 'DIAN did not send a technical key for that range');
    await srv(db, 'srv_direct_secrets', { p_tenant: tenant, p_scheme: 'dian', p_data: { technical_key: pick.technicalKey } });
    const { technicalKey, ...range } = pick;
    res.json({ ok: true, range });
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
