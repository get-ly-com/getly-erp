import type { NextApiRequest, NextApiResponse } from 'next';
import { createClient } from '@supabase/supabase-js';

const supabase = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL || '',
  process.env.SUPABASE_SERVICE_ROLE_KEY || ''
);

export default async function handler(
  req: NextApiRequest,
  res: NextApiResponse
) {
  if (req.method !== 'GET') {
    return res.status(405).json({ error: 'Method not allowed' });
  }

  try {
    const { product_id } = req.query;

    if (!product_id) {
      return res.status(400).json({ error: 'product_id is required' });
    }

    // Call the RPC function to get supply chain transparency summary
    const { data, error } = await supabase.rpc(
      'get_supply_chain_transparency_summary',
      {
        p_product_id: product_id,
      }
    );

    if (error) {
      console.error('RPC error:', error);
      return res.status(500).json({ error: error.message });
    }

    return res.status(200).json(data || []);
  } catch (error) {
    console.error('API error:', error);
    return res
      .status(500)
      .json({
        error: error instanceof Error ? error.message : 'Internal server error',
      });
  }
}
