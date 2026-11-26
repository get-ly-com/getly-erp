import type { NextApiRequest, NextApiResponse } from 'next';
import { buildDocument, BuildError, Source } from '@/lib/zatca/build';
import { certFromToken } from '@/lib/zatca/certs';
import { signDocument } from '@/lib/zatca/sign';
import { Context, handle, HttpError, isUuid, sendClaimed, srv, userClient } from '@/lib/zatca/server';

// Issues one e-invoice: builds the UBL XML for an invoice or credit note, takes the next number in
// the company's invoice chain (ICV and previous hash), signs it, stores it, and sends it to ZATCA:
// standard (B2B) invoices to clearance, simplified (B2C) ones to reporting. If ZATCA can't be
// reached the signed XML waits in the retry queue; it is never signed twice, because the next
// invoice's hash chain already points at it. Demo companies sign locally and stop there.

export const config = { maxDuration: 60 };

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const { tenant, source_type, source_id, flow } = req.body || {};
  if (!isUuid(tenant) || !isUuid(source_id) || !['invoice', 'credit_note'].includes(source_type)) throw new HttpError(400, 'Choose an invoice or credit note');
  if (flow !== undefined && flow !== null && flow !== 'clearance' && flow !== 'reporting') throw new HttpError(400, 'Choose standard or simplified');
  const db = userClient(req);
  const ctx = await srv<Context>(db, 'srv_context', { p_tenant: tenant });
  const p = ctx.profile;
  if (p.status !== 'active' || !p.production_cert || !ctx.private_key) throw new HttpError(400, 'Finish onboarding with ZATCA before issuing e-invoices');

  const src = await srv<Source>(db, 'srv_source', { p_tenant: tenant, p_type: source_type, p_id: source_id });
  if (source_type === 'credit_note' && src.original && src.original.status === 'rejected') throw new HttpError(400, 'The original invoice was rejected by ZATCA. Fix and issue it first.');
  let built;
  try {
    built = buildDocument(p, src, { flow: flow || undefined });
  } catch (err: any) {
    throw new HttpError(400, err instanceof BuildError ? err.message : 'This document can’t be turned into an e-invoice');
  }

  const reserved = await srv<{ id: string; icv: number; pih: string; uuid: string }>(db, 'srv_reserve', {
    p_tenant: tenant,
    p_data: {
      source_type, source_id, flow: built.flow, doc_kind: built.doc.kind, number: built.doc.number,
      billing_reference: built.doc.billingReference, original_id: src.original?.id || null, customer_name: built.customerName,
      issue_at: `${built.doc.issueDate}T${built.doc.issueTime}+03:00`
    }
  });

  let signed;
  try {
    signed = signDocument({ ...built.doc, icv: reserved.icv, pih: reserved.pih, uuid: reserved.uuid }, certFromToken(p.production_cert), ctx.private_key,
      { developerPortal: p.environment === 'developer' || ctx.is_demo });
  } catch (err: any) {
    await srv(db, 'srv_release', { p_tenant: tenant, p_doc: reserved.id, p_message: `Signing failed: ${err?.message || err}` });
    throw new HttpError(400, `It couldn’t be signed: ${err?.message || 'unknown problem'}`);
  }
  await srv(db, 'srv_signed', {
    p_tenant: tenant, p_doc: reserved.id,
    p_data: {
      hash: signed.hash, xml: signed.xml, qr: signed.qr, currency: built.doc.currency, demo: ctx.is_demo,
      total_excl: signed.totals.taxExclusive, vat_total: signed.totals.vat, total_incl: signed.totals.taxInclusive
    }
  });
  if (ctx.is_demo) {
    res.json({ id: reserved.id, status: 'demo', icv: reserved.icv });
    return;
  }

  const claimed = await srv(db, 'srv_claim', { p_tenant: tenant, p_doc: reserved.id });
  if (!claimed) {
    res.json({ id: reserved.id, status: 'queued', icv: reserved.icv });
    return;
  }
  const result = await sendClaimed(db, tenant, ctx, claimed);
  res.json({ id: reserved.id, icv: reserved.icv, ...result });
});
