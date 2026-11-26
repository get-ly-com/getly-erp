import { NextApiRequest, NextApiResponse } from 'next';
import { supabase } from '@/lib/supabase';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  const { tenantId } = req.query as { tenantId: string };
  const authHeader = req.headers.authorization;

  if (!authHeader || !tenantId) {
    return res.status(401).json({ error: 'Unauthorized' });
  }

  try {
    if (req.method === 'POST' && req.body.action === 'calculate') {
      // Calculate inventory valuation for item
      const { inventoryItemId } = req.body;

      const { data, error } = await supabase.rpc('calculate_inventory_valuation', {
        p_tenant: tenantId,
        p_inventory_item_id: inventoryItemId,
      });

      if (error) throw error;
      return res.status(200).json(data[0]);
    }

    if (req.method === 'GET' && req.query.total === 'true') {
      // Get total inventory value with risk metrics
      const { data, error } = await supabase.rpc('get_total_inventory_value', {
        p_tenant: tenantId,
      });

      if (error) throw error;
      return res.status(200).json(data[0]);
    }

    if (req.method === 'POST' && req.body.action === 'request_liquidity') {
      // Request inventory liquidity (convert to cash)
      const { percentage, partner } = req.body;

      const { data, error } = await supabase.rpc('request_liquidity', {
        p_tenant: tenantId,
        p_percentage: percentage || 60,
        p_partner: partner || 'stripe_capital',
      });

      if (error) throw error;
      return res.status(200).json(data[0]);
    }

    if (req.method === 'POST' && req.body.action === 'accept_liquidity') {
      // Accept liquidity offer and settle
      const { offerId } = req.body;

      const { data, error } = await supabase.rpc('accept_liquidity_offer', {
        p_tenant: tenantId,
        p_offer_id: offerId,
      });

      if (error) throw error;
      return res.status(200).json({ settlement: data[0], status: 'processing' });
    }

    res.status(405).json({ error: 'Method not allowed' });
  } catch (error) {
    console.error('Valuation API error:', error);
    res.status(500).json({ error: 'Internal server error' });
  }
}
