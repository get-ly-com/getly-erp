import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, limit, sendError, signedIn, subOf } from '@/lib/serverDb';

// POST /api/market/affiliates
// { action: 'list' } - owner: get all affiliates with earnings
// { action: 'apply', name, email, phone?, notes? } - anyone: apply for program
// { action: 'approve', affiliate_id, commission_rate } - owner: approve affiliate
// { action: 'reject', affiliate_id, reason? } - owner: reject affiliate

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  try {
    limit(req);
    const { tenant } = signedIn(req);
    const db = subOf(req);
    const { action, ...body } = req.body || {};

    if (action === 'list') {
      const { data, error } = await db.schema('market').rpc('list_affiliates', { p_tenant: tenant });
      if (error) throw new RouteError(error.message, error.code === '42501' ? 403 : 400);
      return res.status(200).json(data);
    }

    if (action === 'apply') {
      const { name, email, phone, notes } = body;
      const { data, error } = await db.schema('market').rpc('apply_affiliate', {
        p_tenant: tenant,
        p_name: name,
        p_email: email,
        p_phone: phone || null,
        p_notes: notes || null,
      });
      if (error) throw new RouteError(error.message, error.code === '42501' ? 403 : 400);
      return res.status(200).json({ id: data });
    }

    if (action === 'approve') {
      const { affiliate_id, commission_rate } = body;
      const { error } = await db.schema('market').rpc('approve_affiliate', {
        p_tenant: tenant,
        p_affiliate_id: affiliate_id,
        p_commission_rate: commission_rate,
      });
      if (error) throw new RouteError(error.message, error.code === '42501' ? 403 : 400);
      return res.status(200).json({ ok: true });
    }

    if (action === 'reject') {
      const { affiliate_id, reason } = body;
      const { error } = await db.schema('market').rpc('reject_affiliate', {
        p_tenant: tenant,
        p_affiliate_id: affiliate_id,
        p_reason: reason || null,
      });
      if (error) throw new RouteError(error.message, error.code === '42501' ? 403 : 400);
      return res.status(200).json({ ok: true });
    }

    throw new RouteError('action required', 400);
  } catch (err) {
    sendError(res, err);
  }
}
