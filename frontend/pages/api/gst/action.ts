import type { NextApiRequest, NextApiResponse } from 'next';
import { handle, HttpError, isUuid, userClient } from '@/lib/zatca/server';
import { cancel, check, Doc, GstContext, gstSrv, makeEwb } from '@/lib/gstIrp/server';
import { TRANS_MODES } from '@/lib/gstIrp/build';

// IRP actions on a document, as the signed-in person:
//   action "check"   sign in to the IRP with the saved credentials
//   action "cancel"  cancel an IRN (within 24 hours, before any e-way bill)
//   action "ewb"     make an e-way bill from the IRN with transport details

export const config = { maxDuration: 60 };

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const { tenant, action, doc_id } = req.body || {};
  if (!isUuid(tenant)) throw new HttpError(400, 'Choose a company');
  const db = userClient(req);
  const ctx = await gstSrv<GstContext>(db, 'gst_srv_context', { p_tenant: tenant });
  if (ctx.is_demo) throw new HttpError(400, 'Demo companies never send anything to the IRP');
  if (action === 'check') { res.json(await check(db, tenant, ctx)); return; }
  if (!isUuid(doc_id)) throw new HttpError(400, 'Choose a document');
  const doc = await gstSrv<Doc>(db, 'gst_srv_doc', { p_tenant: tenant, p_doc: doc_id });
  if (doc.environment !== ctx.settings.environment) throw new HttpError(400, `This document was registered in ${doc.environment}, but the company now uses ${ctx.settings.environment}`);
  if (action === 'cancel') {
    const reason = String(req.body.reason || '');
    if (!['1', '2', '3', '4'].includes(reason)) throw new HttpError(400, 'Choose why it is being cancelled');
    res.json(await cancel(db, tenant, ctx, doc, reason as '1' | '2' | '3' | '4', String(req.body.remark || '').slice(0, 100)));
    return;
  }
  if (action === 'ewb') {
    const t = req.body.transport || {};
    const distance = Number(t.distance);
    if (!Number.isFinite(distance) || distance < 0 || distance > 4000) throw new HttpError(400, 'Give the distance in km (0 to 4,000). 0 lets the portal work it out from the PIN codes.');
    const mode = t.mode ? String(t.mode) : null;
    if (mode && !TRANS_MODES.some((m) => m.id === mode)) throw new HttpError(400, 'Choose road, rail, air or ship');
    res.json(await makeEwb(db, tenant, ctx, doc, {
      distance, mode: mode as any, transporter_gstin: t.transporter_gstin || null, transporter_name: t.transporter_name || null,
      doc_no: t.doc_no || null, doc_date: t.doc_date || null, vehicle_no: t.vehicle_no || null, vehicle_type: t.vehicle_type === 'O' ? 'O' : 'R'
    }));
    return;
  }
  throw new HttpError(400, 'Unknown action');
});
