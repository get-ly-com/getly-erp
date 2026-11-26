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
      issuerTenantId,
      issuerName,
      tokenType,
      verificationTarget,
      verificationData,
      expiresInDays = 365,
    } = req.body;

    // Validate required fields
    if (!issuerTenantId || !issuerName || !tokenType) {
      return res.status(400).json({ error: 'Missing required fields' });
    }

    // Generate compliance token
    const { data, error } = await supabase.rpc(
      'governance_ecosystem.rpc_generate_compliance_token',
      {
        p_issuer_tenant_id: issuerTenantId,
        p_issuer_name: issuerName,
        p_token_type: tokenType,
        p_verification_target: verificationTarget,
        p_verification_data: verificationData || {},
        p_expires_in_days: expiresInDays,
      }
    );

    if (error) {
      return res.status(400).json({ error: error.message });
    }

    return res.status(200).json({
      success: true,
      token: data?.[0],
      message: 'Compliance token generated successfully',
    });
  } catch (error) {
    console.error('Token generation error:', error);
    return res.status(500).json({ error: 'Internal server error' });
  }
}
