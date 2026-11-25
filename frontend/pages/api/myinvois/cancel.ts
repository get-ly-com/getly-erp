import type { NextApiRequest, NextApiResponse } from 'next';
import { handle, HttpError, isUuid, userClient } from '@/lib/zatca/server';
import { cancelDocument, problems } from '@/lib/myinvois/api';
import { MyContext, mySrv, token } from '@/lib/myinvois/server';

// Cancels a validated e-invoice with LHDN. LHDN allows this for 72 hours after validation;
// after that the supplier issues a credit note instead.

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const { tenant, document_id } = req.body || {};
  const reason = String(req.body?.reason || '').trim().slice(0, 300);
  if (!isUuid(tenant) || !isUuid(document_id)) throw new HttpError(400, 'Choose an e-invoice');
  if (reason.length < 3) throw new HttpError(400, 'Say why it is being cancelled');
  const db = userClient(req);
  const ctx = await mySrv<MyContext>(db, 'my_srv_context', { p_tenant: tenant });
  if (ctx.is_demo) throw new HttpError(400, 'Demo companies never send anything to LHDN');
  const doc = await mySrv<any>(db, 'my_srv_document', { p_tenant: tenant, p_doc: document_id });
  if (!doc) throw new HttpError(404, 'Not found');
  if (doc.status !== 'valid' || !doc.uuid) throw new HttpError(400, 'Only a valid e-invoice can be cancelled');
  if (!doc.cancel_until || new Date(doc.cancel_until).getTime() < Date.now()) throw new HttpError(400, 'The 72 hours for cancelling have passed. Issue a credit note instead.');
  if (doc.environment !== ctx.settings.environment) throw new HttpError(400, `This was sent to the LHDN ${doc.environment}; switch back to it to cancel`);
  const a = await cancelDocument(doc.environment, await token(ctx), doc.uuid, reason);
  if (!a.ok) throw new HttpError(a.status >= 500 || a.status === 0 ? 503 : 400, problems(a.body, `LHDN didn’t cancel it (HTTP ${a.status}).`)[0].plain);
  const row = await mySrv(db, 'my_srv_result', { p_tenant: tenant, p_doc: doc.id, p_data: { status: 'cancelled', cancel_reason: reason, response: a.body } });
  res.json(row);
});
