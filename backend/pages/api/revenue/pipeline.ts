import { NextApiRequest, NextApiResponse } from 'next';
import { supabase } from '@/lib/supabase';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  const { tenantId } = req.query as { tenantId: string };

  try {
    if (req.method === 'GET' && req.query.summary === 'true') {
      const { data, error } = await supabase.rpc('get_pipeline_summary', { p_tenant: tenantId });
      if (error) throw error;
      return res.status(200).json(data[0]);
    }

    if (req.method === 'POST' && req.body.action === 'score_deal') {
      const { opportunityId, engagement, budget, decisionMaker, timeline, competitive } = req.body;
      const { data, error } = await supabase.rpc('score_deal', {
        p_tenant: tenantId,
        p_opportunity_id: opportunityId,
        p_engagement: engagement,
        p_budget: budget,
        p_decision_maker: decisionMaker,
        p_timeline: timeline,
        p_competitive: competitive,
      });
      if (error) throw error;
      return res.status(200).json(data[0]);
    }

    if (req.method === 'POST' && req.body.action === 'auto_advance') {
      const { data, error } = await supabase.rpc('auto_advance_pipeline', { p_tenant: tenantId });
      if (error) throw error;
      return res.status(200).json(data[0]);
    }

    res.status(405).json({ error: 'Method not allowed' });
  } catch (error) {
    console.error('Pipeline API error:', error);
    res.status(500).json({ error: 'Internal server error' });
  }
}
