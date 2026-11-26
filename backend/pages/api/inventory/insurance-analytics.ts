import { NextApiRequest, NextApiResponse } from 'next';
import { supabase } from '@/lib/supabase';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  const { tenantId } = req.query as { tenantId: string };
  const authHeader = req.headers.authorization;

  if (!authHeader || !tenantId) {
    return res.status(401).json({ error: 'Unauthorized' });
  }

  try {
    if (req.method === 'POST' && req.body.action === 'enroll_insurance') {
      // Enroll in zero-stockout insurance
      const { inventoryItemId, avgInventoryValue } = req.body;

      const { data, error } = await supabase.rpc('enroll_insurance', {
        p_tenant: tenantId,
        p_inventory_item_id: inventoryItemId,
        p_avg_inventory_value: avgInventoryValue,
      });

      if (error) throw error;
      return res.status(200).json({ insurance: data[0], enrolled: true });
    }

    if (req.method === 'POST' && req.body.action === 'file_claim') {
      // File insurance claim for stockout incident
      const { insuranceId, lostSales, lostProfit, description } = req.body;

      const { data, error } = await supabase.rpc('file_insurance_claim', {
        p_tenant: tenantId,
        p_insurance_id: insuranceId,
        p_lost_sales: lostSales,
        p_lost_profit: lostProfit,
        p_description: description,
      });

      if (error) throw error;
      return res.status(200).json({ claim: data[0], status: 'filed' });
    }

    if (req.method === 'POST' && req.body.action === 'benchmark_comparison') {
      // Calculate performance vs. competitors
      const { tradeId, region } = req.body;

      const { data, error } = await supabase.rpc('calculate_benchmark_comparison', {
        p_tenant: tenantId,
        p_trade_id: tradeId,
        p_region: region,
      });

      if (error) throw error;
      return res.status(200).json({ comparison: data[0] });
    }

    if (req.method === 'POST' && req.body.action === 'detect_trends') {
      // Detect demand trends for arbitrage
      const { tradeId } = req.body;

      const { data, error } = await supabase.rpc('detect_demand_trends', {
        p_source_tenant: tenantId,
        p_trade_id: tradeId,
      });

      if (error) throw error;
      return res.status(200).json({ trends: data || [] });
    }

    if (req.method === 'GET' && req.query.pool === 'true') {
      // Get insurance pool health
      const { data, error } = await supabase.rpc('get_insurance_pool_health', {
        p_tenant: tenantId,
      });

      if (error) throw error;
      return res.status(200).json({ pool: data[0] });
    }

    res.status(405).json({ error: 'Method not allowed' });
  } catch (error) {
    console.error('Insurance Analytics API error:', error);
    res.status(500).json({ error: 'Internal server error' });
  }
}
