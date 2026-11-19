import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, sendError, signedIn } from '@/lib/serverDb';
import { acall, lean, requireManager } from '@/lib/lean';

// POST /api/banking/lean/finish  { tenant }
// After Lean's screen closes with SUCCESS: reads the company's connected banks from Lean and saves
// each account so an owner can link it to a cash account in the chart.
export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    const { tenant, db } = signedIn(req);
    const overview = await acall<any>(db, 'feed_overview', { p_tenant: tenant });
    requireManager(overview);
    if (!overview.customer_id) throw new RouteError('Connect a bank first');

    const entities = await lean<any[]>(`/customers/v1/${encodeURIComponent(overview.customer_id)}/entities`);
    let saved = 0;
    for (const entity of Array.isArray(entities) ? entities : []) {
      if (!entity?.id || entity?.permissions?.transactions === false) continue;
      const result = await lean<any>(`/data/v2/accounts?entity_id=${encodeURIComponent(entity.id)}&page=0&size=100`);
      const accounts = (result?.data?.accounts || []).filter((a: any) => a?.account_id && a?.status !== 'DISABLED').map((a: any) => {
        const iban = (a.account || []).find((x: any) => x?.scheme_name === 'IBAN')?.identification || (a.account || [])[0]?.identification || '';
        return {
          external_account_id: String(a.account_id),
          account_name: a.nickname || a.description || a.account_sub_type || 'Account',
          account_hint: iban ? `…${String(iban).slice(-4)}` : '',
          currency: a.currency || ''
        };
      });
      saved += await acall<number>(db, 'save_feed_accounts', {
        p_tenant: tenant, p_entity: String(entity.id), p_bank: entity?.bank_details?.name || entity?.bank_identifier || 'Bank', p_accounts: accounts
      });
    }
    res.status(200).json({ saved });
  } catch (err) {
    sendError(res, err);
  }
}
