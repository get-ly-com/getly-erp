import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, limit, sendError, signedIn, subOf } from '@/lib/serverDb';

// POST /api/market/affiliate-links
// { action: 'create', affiliate_id, utm_campaign? } - owner: create a new referral link

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  try {
    limit(req);
    const { tenant } = signedIn(req);
    const db = subOf(req);
    const { action, ...body } = req.body || {};

    if (action === 'create') {
      const { affiliate_id, utm_campaign } = body;
      const { data, error } = await db.schema('market').rpc('create_referral_link', {
        p_tenant: tenant,
        p_affiliate_id: affiliate_id,
        p_utm_campaign: utm_campaign || null,
      });
      if (error) throw new RouteError(error.message, error.code === '42501' ? 403 : 400);
      return res.status(200).json(data);
    }

    throw new RouteError('action required', 400);
  } catch (err) {
    sendError(res, err);
  }
}
