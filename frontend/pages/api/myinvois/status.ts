import type { NextApiRequest, NextApiResponse } from 'next';
import { handle, HttpError, isUuid, userClient } from '@/lib/zatca/server';
import { Claimed, MyContext, mySrv, pollClaimed } from '@/lib/myinvois/server';

// Asks LHDN for the current status of a submitted document (valid, invalid or cancelled)

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const { tenant, document_id } = req.body || {};
  if (!isUuid(tenant) || !isUuid(document_id)) throw new HttpError(400, 'Choose an e-invoice');
  const db = userClient(req);
  const ctx = await mySrv<MyContext>(db, 'my_srv_context', { p_tenant: tenant });
  const doc = await mySrv<Claimed | null>(db, 'my_srv_document', { p_tenant: tenant, p_doc: document_id });
  if (!doc) throw new HttpError(404, 'Not found');
  if (!doc.submission_uid || !doc.uuid) throw new HttpError(400, 'This one hasn’t reached LHDN yet');
  if (doc.environment !== ctx.settings.environment) throw new HttpError(400, `This was sent to the LHDN ${doc.environment}; switch back to it to check`);
  res.json(await pollClaimed(db, tenant, ctx, doc));
});
