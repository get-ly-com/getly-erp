import type { NextApiRequest, NextApiResponse } from 'next';
import { handle, HttpError, isUuid, userClient } from '@/lib/zatca/server';
import { Doc, GstContext, gstSrv, sendClaimed } from '@/lib/gstIrp/server';

// Registers one invoice or credit note with the IRP now, as the signed-in person, and returns the IRN.
// options (supply type, place of supply, export details, e-way bill transport) are kept on the document.
// If the IRP can't be reached the document stays queued and /api/gst/queue tries again.

export const config = { maxDuration: 60 };

const OPTION_KEYS = ['supply_type', 'place_of_supply', 'reverse_charge', 'igst_on_intra', 'export', 'ship_to', 'ewb'];

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const { tenant, source_type, source_id, options } = req.body || {};
  if (!isUuid(tenant) || !isUuid(source_id)) throw new HttpError(400, 'Choose an invoice or credit note');
  if (source_type !== 'invoice' && source_type !== 'credit_note') throw new HttpError(400, 'Choose an invoice or credit note');
  const opts: Record<string, unknown> = {};
  if (options && typeof options === 'object') for (const k of OPTION_KEYS) if (options[k] != null && options[k] !== '') opts[k] = options[k];
  if (JSON.stringify(opts).length > 4000) throw new HttpError(400, 'Too much detail');
  const db = userClient(req);
  const ctx = await gstSrv<GstContext>(db, 'gst_srv_context', { p_tenant: tenant });
  if (!ctx.settings.enabled) throw new HttpError(400, 'GST e-invoicing is switched off for this company. Switch it on on the GST e-invoice page.');
  const claimed = await gstSrv<Doc | null>(db, 'gst_srv_open', { p_tenant: tenant, p_source_type: source_type, p_source: source_id, p_options: opts });
  if (!claimed) throw new HttpError(409, 'This one is being sent to the IRP right now');
  if (claimed.status === 'demo') { res.json({ id: claimed.id, status: 'demo', irn: null, errors: [{ code: 'DEMO', plain: 'Demo companies never send anything to the IRP.' }] }); return; }
  res.json(await sendClaimed(db, tenant, ctx, claimed));
});
