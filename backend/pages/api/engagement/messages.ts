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

  const { id } = req.query;

  try {
    if (req.method === 'GET') {
      if (id === undefined) {
        return listMessages(req, res, tenantId);
      } else {
        return getMessage(req, res, tenantId, String(id));
      }
    }

    res.status(405).json({ error: 'Method not allowed' });
  } catch (error) {
    console.error('Message API error:', error);
    respondWithError(res, 500, 'Internal server error');
  }
}

async function listMessages(req: NextApiRequest, res: NextApiResponse, tenantId: string) {
  const { limit = 50, offset = 0, campaign_id, status, contact_id } = req.query;

  let query = supabase
    .from('engagement.messages')
    .select('*')
    .eq('tenant_id', tenantId);

  if (campaign_id) query = query.eq('campaign_id', campaign_id);
  if (status) query = query.eq('status', status);
  if (contact_id) query = query.eq('contact_id', contact_id);

  const { data, error } = await query
    .order('created_at', { ascending: false })
    .range(Number(offset), Number(offset) + Number(limit) - 1);

  if (error) return respondWithError(res, 400, error.message);
  respondWithSuccess(res, data);
}

async function getMessage(req: NextApiRequest, res: NextApiResponse, tenantId: string, id: string) {
  const { data, error } = await supabase
    .from('engagement.messages')
    .select('*')
    .eq('tenant_id', tenantId)
    .eq('id', id)
    .single();

  if (error) return respondWithError(res, 404, 'Message not found');
  respondWithSuccess(res, data);
}
