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
    const { transactionId, transactionType, tenantId, tokenId } = req.body;

    // Validate required fields
    if (!transactionId || !transactionType || !tenantId || !tokenId) {
      return res.status(400).json({ error: 'Missing required fields' });
    }

    // Verify transaction with token
    const { data, error } = await supabase.rpc(
      'governance_ecosystem.rpc_verify_transaction_with_token',
      {
        p_transaction_id: transactionId,
        p_transaction_type: transactionType,
        p_tenant_id: tenantId,
        p_token_id: tokenId,
      }
    );

    if (error) {
      return res.status(400).json({ error: error.message });
    }

    const verification = data?.[0];

    return res.status(200).json({
      success: verification?.can_proceed,
      verification,
      message: verification?.can_proceed
        ? 'Transaction verified - can proceed'
        : `Transaction blocked: ${verification?.block_reason}`,
    });
  } catch (error) {
    console.error('Transaction verification error:', error);
    return res.status(500).json({ error: 'Internal server error' });
  }
}
