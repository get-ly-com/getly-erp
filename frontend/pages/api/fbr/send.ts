import type { NextApiRequest, NextApiResponse } from 'next';
import { handle, HttpError, isUuid, userClient } from '@/lib/zatca/server';
import { Claimed, FbrContext, fbrSrv, sendClaimed } from '@/lib/fbr/server';

// Sends one invoice (kind "di") or till sale (kind "pos") to FBR now, as the signed-in person.
// action "validate" only checks an invoice with FBR's validate API (no FBR number is issued).
// The till calls this straight after a sale so the FBR number is on the receipt; if FBR can't be
// reached the sale stays queued and /api/fbr/queue reports it later.

export const config = { maxDuration: 60 };

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const { tenant, kind, source_id, action, scenario } = req.body || {};
  if (!isUuid(tenant) || !isUuid(source_id)) throw new HttpError(400, 'Choose an invoice or sale');
  if (kind !== 'di' && kind !== 'pos') throw new HttpError(400, 'Choose Digital Invoicing or POS');
  if (scenario != null && !/^SN\d{3}$/.test(String(scenario))) throw new HttpError(400, 'Unknown FBR scenario');
  const db = userClient(req);
  const ctx = await fbrSrv<FbrContext>(db, 'fbr_srv_context', { p_tenant: tenant });
  if (kind === 'pos' && !ctx.settings.pos_enabled) throw new HttpError(400, 'FBR POS reporting is switched off for this company');
  if (kind === 'di' && !ctx.settings.di_enabled) throw new HttpError(400, 'FBR Digital Invoicing is switched off for this company');
  const claimed = await fbrSrv<Claimed | null>(db, 'fbr_srv_open', { p_tenant: tenant, p_kind: kind, p_source: source_id });
  if (!claimed) throw new HttpError(409, 'This one is being sent to FBR right now');
  if (claimed.status === 'demo') { res.json({ id: claimed.id, status: 'demo', fbr_number: null, errors: [{ code: 'DEMO', plain: 'Demo companies never send anything to FBR.' }] }); return; }
  res.json(await sendClaimed(db, tenant, ctx, claimed, { validateOnly: action === 'validate' && kind === 'di', scenario: scenario || null }));
});
