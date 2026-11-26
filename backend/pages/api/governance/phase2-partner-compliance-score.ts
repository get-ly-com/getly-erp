import { NextApiRequest, NextApiResponse } from 'next';
import { createClient } from '@supabase/supabase-js';

const supabase = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL!,
  process.env.SUPABASE_SERVICE_KEY!
);

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  // GET: Retrieve partner compliance score
  // POST: Recalculate compliance score

  try {
    const { partnerId } = req.query;

    if (!partnerId) {
      return res.status(400).json({ error: 'Partner ID required' });
    }

    if (req.method === 'GET') {
      // Get current compliance score
      const { data, error } = await supabase
        .from('governance_ecosystem.partner_compliance_scores')
        .select('*')
        .eq('partner_id', partnerId)
        .single();

      if (error) {
        return res.status(400).json({ error: error.message });
      }

      return res.status(200).json({
        score: data,
      });
    }

    if (req.method === 'POST') {
      // Recalculate compliance score
      const { data, error } = await supabase.rpc(
        'governance_ecosystem.rpc_calculate_partner_compliance_score',
        {
          p_partner_id: partnerId,
        }
      );

      if (error) {
        return res.status(400).json({ error: error.message });
      }

      return res.status(200).json({
        success: true,
        complianceData: data?.[0],
        message: 'Compliance score recalculated',
      });
    }

    return res.status(405).json({ error: 'Method not allowed' });
  } catch (error) {
    console.error('Compliance score error:', error);
    return res.status(500).json({ error: 'Internal server error' });
  }
}
