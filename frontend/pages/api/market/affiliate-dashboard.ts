import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, limit, sendError, signedIn, subOf } from '@/lib/serverDb';

// POST /api/market/affiliate-dashboard
// { action: 'get', affiliate_id } - affiliate or owner: get dashboard data

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  try {
    limit(req);
    const { tenant } = signedIn(req);
    const db = subOf(req);
    const { action, ...body } = req.body || {};

    if (action === 'get') {
      const { affiliate_id } = body;
      const { data, error } = await db.schema('market').rpc('affiliate_dashboard', {
        p_tenant: tenant,
        p_affiliate_id: affiliate_id,
      });
      if (error) throw new RouteError(error.message, error.code === '42501' ? 403 : 400);
      return res.status(200).json(data);
    }

    throw new RouteError('action required', 400);
  } catch (err) {
    sendError(res, err);
  }
}
