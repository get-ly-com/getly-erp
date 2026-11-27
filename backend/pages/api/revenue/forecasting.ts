import { NextApiRequest, NextApiResponse } from 'next';
import { supabase } from '@/lib/supabase';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  const { tenantId } = req.query as { tenantId: string };

  try {
    if (req.method === 'POST' && req.body.action === 'generate_forecast') {
      const { forecastPeriod, forecastType } = req.body;
      const { data, error } = await supabase.rpc('generate_forecast', {
        p_tenant: tenantId,
        p_forecast_period: forecastPeriod,
        p_forecast_type: forecastType || 'likely',
      });
      if (error) throw error;
      return res.status(200).json(data[0]);
    }

    if (req.method === 'POST' && req.body.action === 'recommend_quotas') {
      const { data, error } = await supabase.rpc('recommend_quota_adjustments', { p_tenant: tenantId });
      if (error) throw error;
      return res.status(200).json({ recommendations: data || [] });
    }

    res.status(405).json({ error: 'Method not allowed' });
  } catch (error) {
    console.error('Forecasting API error:', error);
    res.status(500).json({ error: 'Internal server error' });
  }
}
