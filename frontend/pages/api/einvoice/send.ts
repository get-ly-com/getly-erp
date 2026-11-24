import type { NextApiRequest, NextApiResponse } from 'next';
import { Context, handle, HttpError, isUuid, sendClaimed, srv, userClient } from '@/lib/zatca/server';

// Sends an already signed document again (a retry from the list). The XML is sent exactly as it
// was signed, so the invoice chain stays intact.

export const config = { maxDuration: 60 };

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const { tenant, document_id } = req.body || {};
  if (!isUuid(tenant) || !isUuid(document_id)) throw new HttpError(400, 'Choose a document');
  const db = userClient(req);
  const ctx = await srv<Context>(db, 'srv_context', { p_tenant: tenant });
  if (ctx.is_demo) throw new HttpError(400, 'Demo companies never send anything to ZATCA');
  const claimed = await srv(db, 'srv_claim', { p_tenant: tenant, p_doc: document_id });
  if (!claimed) throw new HttpError(409, 'This one is already being sent, or has gone through');
  res.json(await sendClaimed(db, tenant, ctx, claimed));
});
