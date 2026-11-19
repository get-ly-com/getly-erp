import { NextApiRequest, NextApiResponse } from 'next';
import { createClient } from '@supabase/supabase-js';
import { getTenantIdFromRequest, respondWithError, respondWithSuccess, generateApiKey, hashApiKey } from '@/lib/engagement';

const supabase = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL || '',
  process.env.SUPABASE_SERVICE_ROLE_KEY || ''
);

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  const tenantId = await getTenantIdFromRequest(req);
  if (!tenantId) return respondWithError(res, 401, 'Unauthorized');

  try {
    if (req.url?.includes('/api-keys')) {
      return handleApiKeys(req, res, tenantId);
    }

    if (req.method === 'GET') {
      return getSettings(req, res, tenantId);
    } else if (req.method === 'PUT') {
      return updateSettings(req, res, tenantId);
    }

    res.status(405).json({ error: 'Method not allowed' });
  } catch (error) {
    console.error('Settings API error:', error);
    respondWithError(res, 500, 'Internal server error');
  }
}

async function getSettings(req: NextApiRequest, res: NextApiResponse, tenantId: string) {
  const { data, error } = await supabase
    .from('engagement.settings')
    .select('*')
    .eq('tenant_id', tenantId)
    .single();

  if (error || !data) {
    // Create default settings if not exists
    const { data: newSettings, error: createError } = await supabase
      .from('engagement.settings')
      .insert({
        tenant_id: tenantId,
        currency: 'USD',
        marketing_message_rate: 0.01,
        utility_message_rate: 0.005,
      })
      .select()
      .single();

    if (createError) return respondWithError(res, 400, createError.message);
    return respondWithSuccess(res, newSettings);
  }

  respondWithSuccess(res, data);
}

async function updateSettings(req: NextApiRequest, res: NextApiResponse, tenantId: string) {
  const { currency, marketing_message_rate, utility_message_rate, whatsapp_phone_id, whatsapp_access_token, whatsapp_verify_token } = req.body;

  const updateData: any = {};
  if (currency !== undefined) updateData.currency = currency;
  if (marketing_message_rate !== undefined) updateData.marketing_message_rate = marketing_message_rate;
  if (utility_message_rate !== undefined) updateData.utility_message_rate = utility_message_rate;

  // Encrypt sensitive data if provided
  if (whatsapp_phone_id !== undefined) updateData.whatsapp_phone_id = whatsapp_phone_id; // In production, encrypt this
  if (whatsapp_access_token !== undefined) updateData.whatsapp_access_token = whatsapp_access_token; // In production, encrypt this
  if (whatsapp_verify_token !== undefined) updateData.whatsapp_verify_token = whatsapp_verify_token;

  const { data, error } = await supabase
    .from('engagement.settings')
    .update(updateData)
    .eq('tenant_id', tenantId)
    .select()
    .single();

  if (error) return respondWithError(res, 400, error.message);
  respondWithSuccess(res, data);
}

async function handleApiKeys(req: NextApiRequest, res: NextApiResponse, tenantId: string) {
  if (req.method === 'POST') {
    return createApiKey(req, res, tenantId);
  } else if (req.method === 'DELETE') {
    return deleteApiKey(req, res, tenantId);
  }

  res.status(405).json({ error: 'Method not allowed' });
}

async function createApiKey(req: NextApiRequest, res: NextApiResponse, tenantId: string) {
  const { name, rate_limit = 1000 } = req.body;

  if (!name) return respondWithError(res, 400, 'API key name required');

  const apiKey = generateApiKey();
  const keyHash = hashApiKey(apiKey);

  const { data, error } = await supabase
    .from('engagement.api_keys')
    .insert({
      tenant_id: tenantId,
      name,
      key_hash: keyHash,
      rate_limit,
      is_active: true,
      created_at: new Date().toISOString(),
    })
    .select()
    .single();

  if (error) return respondWithError(res, 400, error.message);

  respondWithSuccess(res, { ...data, key: apiKey, message: 'Save this key securely, it will not be shown again' });
}

async function deleteApiKey(req: NextApiRequest, res: NextApiResponse, tenantId: string) {
  const { id } = req.query;

  const { error } = await supabase
    .from('engagement.api_keys')
    .delete()
    .eq('tenant_id', tenantId)
    .eq('id', id);

  if (error) return respondWithError(res, 400, error.message);
  respondWithSuccess(res, { success: true });
}
