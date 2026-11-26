import { NextApiRequest, NextApiResponse } from 'next';
import { createClient } from '@supabase/supabase-js';

const supabase = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL!,
  process.env.SUPABASE_SERVICE_KEY!
);

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'GET') {
    return res.status(405).json({ error: 'Method not allowed' });
  }

  try {
    const { tenantId, industryCode, countryCode, limit = 50 } = req.query;

    if (!tenantId) {
      return res.status(400).json({ error: 'Tenant ID required' });
    }

    // Get compliance leaderboard
    const { data: leaderboard, error: leaderboardError } = await supabase.rpc(
      'governance_ecosystem.rpc_rank_ecosystem_by_compliance',
      {
        p_tenant_id: tenantId,
        p_industry_code: industryCode || null,
        p_country_code: countryCode || null,
        p_limit: parseInt(limit as string) || 50,
      }
    );

    if (leaderboardError) {
      return res.status(400).json({ error: leaderboardError.message });
    }

    // Get industry benchmarks if industry specified
    let benchmarks = null;
    if (industryCode) {
      const { data: benchmarkData, error: benchmarkError } = await supabase.rpc(
        'governance_ecosystem.rpc_get_industry_benchmarks',
        {
          p_industry_code: industryCode,
          p_country_code: countryCode || null,
        }
      );

      if (!benchmarkError && benchmarkData) {
        benchmarks = benchmarkData[0];
      }
    }

    return res.status(200).json({
      leaderboard,
      benchmarks,
      totalRanked: leaderboard?.length || 0,
      message: 'Leaderboard and benchmarks retrieved',
    });
  } catch (error) {
    console.error('Leaderboard error:', error);
    return res.status(500).json({ error: 'Internal server error' });
  }
}
