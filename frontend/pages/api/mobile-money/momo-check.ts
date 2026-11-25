import type { NextApiRequest, NextApiResponse } from 'next';
import { handle, HttpError, isUuid, userClient } from '@/lib/zatca/server';
import { mmSrv, settleMomo } from '@/lib/mobileMoneyFeed';

// MoMo calls back only once, so this asks MoMo about every request still waiting (last 7 days)
export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const { tenant } = req.body || {};
  if (!isUuid(tenant)) throw new HttpError(400, 'Choose a company');
  const db = userClient(req);
  const waiting = await mmSrv<any[]>(db, 'mm_srv_momo_waiting', { p_tenant: tenant });
  const outcomes: Record<string, number> = {};
  for (const w of waiting.slice(0, 25)) {
    let outcome = 'error';
    try { outcome = (await settleMomo(db, w, w.reference_id))?.outcome || 'error'; } catch { outcome = 'error'; }
    outcomes[outcome] = (outcomes[outcome] || 0) + 1;
  }
  res.json({ checked: Math.min(waiting.length, 25), outcomes });
});
