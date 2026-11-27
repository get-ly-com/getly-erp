import { NextApiRequest, NextApiResponse } from 'next';
import { supabase } from '@/lib/supabase';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  const { tenantId } = req.query as { tenantId: string };

  try {
    if (req.method === 'GET' && req.query.winloss === 'true') {
      const { data, error } = await supabase.rpc('analyze_win_loss', { p_tenant: tenantId });
      if (error) throw error;
      return res.status(200).json(data[0]);
    }

    if (req.method === 'POST' && req.body.action === 'optimize_pricing') {
      const { productSku } = req.body;
      const { data, error } = await supabase.rpc('optimize_pricing', {
        p_tenant: tenantId,
        p_product_sku: productSku,
      });
      if (error) throw error;
      return res.status(200).json(data[0]);
    }

    res.status(405).json({ error: 'Method not allowed' });
  } catch (error) {
    console.error('Competitive API error:', error);
    res.status(500).json({ error: 'Internal server error' });
  }
}
