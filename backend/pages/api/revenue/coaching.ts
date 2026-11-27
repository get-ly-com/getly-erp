import { NextApiRequest, NextApiResponse } from 'next';
import { supabase } from '@/lib/supabase';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  const { tenantId } = req.query as { tenantId: string };

  try {
    if (req.method === 'POST' && req.body.action === 'generate_coaching') {
      const { salesRepId } = req.body;
      const { data, error } = await supabase.rpc('generate_coaching', {
        p_tenant: tenantId,
        p_sales_rep_id: salesRepId,
      });
      if (error) throw error;
      return res.status(200).json({ coaching: data || [] });
    }

    if (req.method === 'POST' && req.body.action === 'predict_churn') {
      const { accountId } = req.body;
      const { data, error } = await supabase.rpc('predict_churn', {
        p_tenant: tenantId,
        p_account_id: accountId,
      });
      if (error) throw error;
      return res.status(200).json(data[0]);
    }

    if (req.method === 'POST' && req.body.action === 'schedule_retention') {
      const { accountId, actionType, ownerId } = req.body;
      const { data, error } = await supabase.rpc('schedule_retention_action', {
        p_tenant: tenantId,
        p_account_id: accountId,
        p_action_type: actionType,
        p_owner_id: ownerId,
      });
      if (error) throw error;
      return res.status(200).json(data[0]);
    }

    res.status(405).json({ error: 'Method not allowed' });
  } catch (error) {
    console.error('Coaching API error:', error);
    res.status(500).json({ error: 'Internal server error' });
  }
}
