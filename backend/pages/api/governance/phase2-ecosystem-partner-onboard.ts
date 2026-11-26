import { NextApiRequest, NextApiResponse } from 'next';
import { createClient } from '@supabase/supabase-js';

const supabase = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL!,
  process.env.SUPABASE_SERVICE_KEY!
);

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') {
    return res.status(405).json({ error: 'Method not allowed' });
  }

  try {
    const {
      tenantId,
      partnerId,
      partnerName,
      partnerType,
      industryCode,
      industryName,
      countryCode,
      governanceTier = 'standard',
      minComplianceThreshold = 75,
    } = req.body;

    // Validate required fields
    if (!tenantId || !partnerId || !partnerName) {
      return res.status(400).json({ error: 'Missing required fields' });
    }

    // Call RPC to onboard partner
    const { data, error } = await supabase.rpc(
      'governance_ecosystem.rpc_onboard_ecosystem_partner',
      {
        p_tenant_id: tenantId,
        p_partner_id: partnerId,
        p_partner_name: partnerName,
        p_partner_type: partnerType,
        p_industry_code: industryCode,
        p_industry_name: industryName,
        p_country_code: countryCode,
        p_governance_tier: governanceTier,
        p_min_compliance_threshold: minComplianceThreshold,
      }
    );

    if (error) {
      return res.status(400).json({ error: error.message });
    }

    // Calculate initial compliance score
    if (data?.[0]?.partner_uuid) {
      await supabase.rpc(
        'governance_ecosystem.rpc_calculate_partner_compliance_score',
        {
          p_partner_id: data[0].partner_uuid,
        }
      );
    }

    return res.status(200).json({
      success: true,
      partner: data?.[0],
      message: 'Partner onboarded successfully',
    });
  } catch (error) {
    console.error('Partner onboarding error:', error);
    return res.status(500).json({ error: 'Internal server error' });
  }
}
