import { NextApiRequest, NextApiResponse } from 'next';
import { createClient } from '@supabase/supabase-js';
import { verifyApiKey, respondWithError, respondWithSuccess, attributeOrderToCampaign } from '@/lib/engagement';

const supabase = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL || '',
  process.env.SUPABASE_SERVICE_ROLE_KEY || ''
);

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') {
    return res.status(405).json({ error: 'Method not allowed' });
  }

  try {
    const apiKey = req.headers['x-api-key'] as string;
    if (!apiKey) {
      return respondWithError(res, 401, 'API key required in X-API-Key header');
    }

    const keyData = await verifyApiKey(apiKey);
    if (!keyData) {
      return respondWithError(res, 401, 'Invalid or inactive API key');
    }

    const { external_id, customer_phone, amount, currency = 'USD' } = req.body;

    if (!external_id || !customer_phone || !amount) {
      return respondWithError(res, 400, 'Missing required fields: external_id, customer_phone, amount');
    }

    const { data, error } = await supabase
      .from('engagement.orders')
      .insert({
        tenant_id: keyData.tenant_id,
        external_id,
        customer_phone,
        amount,
        currency,
        status: 'recorded',
        recorded_at: new Date().toISOString(),
      })
      .select()
      .single();

    if (error) return respondWithError(res, 400, error.message);

    // Try to attribute to a campaign if recent message exists
    await attributeOrderToCampaign(keyData.tenant_id, customer_phone, external_id);

    respondWithSuccess(res, data);
  } catch (error) {
    console.error('Order API error:', error);
    respondWithError(res, 500, 'Internal server error');
  }
}
