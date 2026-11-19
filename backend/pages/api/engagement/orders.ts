import { NextApiRequest, NextApiResponse } from 'next';
import { createClient } from '@supabase/supabase-js';
import { getTenantIdFromRequest, respondWithError, respondWithSuccess } from '@/lib/engagement';

const supabase = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL || '',
  process.env.SUPABASE_SERVICE_ROLE_KEY || ''
);

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  const tenantId = await getTenantIdFromRequest(req);
  if (!tenantId) return respondWithError(res, 401, 'Unauthorized');

  if (req.method !== 'GET') {
    return res.status(405).json({ error: 'Method not allowed' });
  }

  try {
    const { limit = 50, offset = 0, campaign_id } = req.query;

    let query = supabase
      .from('engagement.orders')
      .select('*')
      .eq('tenant_id', tenantId);

    if (campaign_id) {
      query = query.eq('campaign_id', campaign_id);
    }

    const { data, error } = await query
      .order('recorded_at', { ascending: false })
      .range(Number(offset), Number(offset) + Number(limit) - 1);

    if (error) return respondWithError(res, 400, error.message);

    // Calculate attribution metrics
    const totalAttributed = (data || []).filter(o => o.campaign_id).length;
    const totalRevenue = (data || []).reduce((sum: number, o: any) => sum + o.amount, 0);
    const attributedRevenue = (data || [])
      .filter(o => o.campaign_id)
      .reduce((sum: number, o: any) => sum + o.amount, 0);

    respondWithSuccess(res, {
      orders: data,
      metrics: {
        total_orders: data?.length || 0,
        attributed_orders: totalAttributed,
        total_revenue: totalRevenue,
        attributed_revenue: attributedRevenue,
        attribution_rate: data?.length ? (totalAttributed / data.length * 100).toFixed(2) : 0,
      },
    });
  } catch (error) {
    console.error('Order API error:', error);
    respondWithError(res, 500, 'Internal server error');
  }
}
