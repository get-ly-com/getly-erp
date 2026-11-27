import { NextApiRequest, NextApiResponse } from 'next';
import { supabase } from '@/lib/supabase';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  const { tenantId } = req.query as { tenantId: string };

  try {
    if (req.method === 'POST' && req.body.action === 'calculate_commission') {
      const { salesRepId, dealId, dealValue, planId } = req.body;
      const { data, error } = await supabase.rpc('calculate_commission', {
        p_tenant: tenantId,
        p_sales_rep_id: salesRepId,
        p_deal_id: dealId,
        p_deal_value: dealValue,
        p_plan_id: planId,
      });
      if (error) throw error;
      return res.status(200).json(data[0]);
    }

    if (req.method === 'POST' && req.body.action === 'generate_payout') {
      const { payoutPeriod } = req.body;
      const { data, error } = await supabase.rpc('generate_payout', {
        p_tenant: tenantId,
        p_payout_period: payoutPeriod,
      });
      if (error) throw error;
      return res.status(200).json(data[0]);
    }

    res.status(405).json({ error: 'Method not allowed' });
  } catch (error) {
    console.error('Commission API error:', error);
    res.status(500).json({ error: 'Internal server error' });
  }
}
