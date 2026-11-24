import type { NextApiRequest, NextApiResponse } from 'next';
import { handle, HttpError, isUuid, userClient } from '@/lib/zatca/server';
import { Claimed, MyContext, mySrv, sendClaimed } from '@/lib/myinvois/server';

// Sends one invoice, credit note or already-made document (source_type "document", for example a
// consolidated e-invoice) to LHDN MyInvois now, as the signed-in person, and waits a few seconds
// for LHDN's validation. If LHDN is still checking, /api/myinvois/queue reads the result later.

export const config = { maxDuration: 60 };

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const { tenant, source_type, source_id } = req.body || {};
  if (!isUuid(tenant) || !isUuid(source_id)) throw new HttpError(400, 'Choose an invoice');
  if (!['invoice', 'credit_note', 'document'].includes(source_type)) throw new HttpError(400, 'Choose an invoice or a credit note');
  const db = userClient(req);
  const ctx = await mySrv<MyContext>(db, 'my_srv_context', { p_tenant: tenant });
  if (!ctx.settings.enabled) throw new HttpError(400, 'MyInvois is switched off for this company. Switch it on in Setup.');
  const claimed = await mySrv<Claimed | null>(db, 'my_srv_open', { p_tenant: tenant, p_source_type: source_type, p_source: source_id });
  if (!claimed) throw new HttpError(409, 'This one is being sent to LHDN right now, or LHDN already has it');
  if (claimed.status === 'demo') { res.json({ id: claimed.id, status: 'demo', errors: [{ code: 'DEMO', plain: 'Demo companies never send anything to LHDN.' }] }); return; }
  res.json(await sendClaimed(db, tenant, ctx, claimed, { waitMs: 15000 }));
});
