import { randomUUID } from 'crypto';
import type { NextApiRequest, NextApiResponse } from 'next';
import { sellerOf } from '@/lib/zatca/build';
import { certFromToken } from '@/lib/zatca/certs';
import { complianceDocs } from '@/lib/zatca/samples';
import { signDocument } from '@/lib/zatca/sign';
import { Context, handle, HttpError, isUuid, sendClaimed, srv, userClient } from '@/lib/zatca/server';

// The go-live test run (Saudi go-live tab): one standard (B2B) and one simplified (B2C) test invoice,
// built from the company's own ZATCA details, signed as the next numbers in its invoice chain and sent
// to ZATCA the same way real invoices go (clearance and reporting). Only in the developer sandbox or
// the simulation environment: the chain there is a test chain, so nothing counts for tax, and
// production refuses outright. The documents are stored with source_type 'test' so they are easy to
// tell apart and never touch a real invoice.

export const config = { maxDuration: 60 };

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const { tenant } = req.body || {};
  if (!isUuid(tenant)) throw new HttpError(400, 'Choose a company first');
  const db = userClient(req);
  const ctx = await srv<Context>(db, 'srv_context', { p_tenant: tenant });
  const p = ctx.profile;
  if (ctx.is_demo) throw new HttpError(400, 'Demo companies never send anything to ZATCA');
  if (p.environment === 'production') throw new HttpError(400, 'Test runs only go to ZATCA’s developer sandbox or simulation. This company is on production, where every invoice counts for tax.');
  if (p.status !== 'active' || !p.production_cert || !ctx.private_key) throw new HttpError(400, 'Finish the onboarding steps first: the test run uses the certificate from the last step.');

  // The sample invoice of each kind the company issues, with a test number so it can't be mistaken for a real one
  const stamp = Date.now().toString(36).toUpperCase();
  const docs = complianceDocs(sellerOf(p), p.invoice_types, new Date()).filter((d) => d.doc.kind === '388');
  const results = [];
  for (const { label, doc } of docs) {
    const flow = doc.simplified ? 'reporting' : 'clearance';
    const number = `TEST-${doc.simplified ? 'B2C' : 'B2B'}-${stamp}`;
    doc.number = number;
    doc.lines = doc.lines.map((l) => ({ ...l, name: l.name.replace('Compliance test', 'Go-live test') }));
    const reserved = await srv<{ id: string; icv: number; pih: string; uuid: string }>(db, 'srv_reserve', {
      p_tenant: tenant,
      p_data: {
        source_type: 'test', source_id: randomUUID(), flow, doc_kind: '388', number, billing_reference: null, original_id: null,
        customer_name: doc.buyer?.name || null, issue_at: `${doc.issueDate}T${doc.issueTime}+03:00`
      }
    });
    let signed;
    try {
      signed = signDocument({ ...doc, icv: reserved.icv, pih: reserved.pih, uuid: reserved.uuid }, certFromToken(p.production_cert), ctx.private_key,
        { developerPortal: p.environment === 'developer' });
    } catch (err: any) {
      await srv(db, 'srv_release', { p_tenant: tenant, p_doc: reserved.id, p_message: `Test run signing failed: ${err?.message || err}` });
      throw new HttpError(400, `The test invoice couldn’t be signed: ${err?.message || 'unknown problem'}`);
    }
    await srv(db, 'srv_signed', {
      p_tenant: tenant, p_doc: reserved.id,
      p_data: { hash: signed.hash, xml: signed.xml, qr: signed.qr, currency: 'SAR', demo: false,
        total_excl: signed.totals.taxExclusive, vat_total: signed.totals.vat, total_incl: signed.totals.taxInclusive }
    });
    const claimed = await srv(db, 'srv_claim', { p_tenant: tenant, p_doc: reserved.id });
    const out = claimed ? await sendClaimed(db, tenant, ctx, claimed) : { status: 'queued', warnings: [], errors: [] };
    results.push({ label: label.startsWith('Standard') ? 'Standard invoice (B2B, cleared by ZATCA)' : 'Simplified invoice (B2C, reported to ZATCA)',
      id: reserved.id, number, flow, icv: reserved.icv, warnings: [], errors: [], ...out });
  }
  const passed = results.length > 0 && results.every((r) => r.status === 'cleared' || r.status === 'reported');
  res.json({ environment: p.environment, passed, results });
});
