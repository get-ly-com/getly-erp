import { NextApiRequest, NextApiResponse } from 'next';
import { createClient } from '@supabase/supabase-js';
import { getTenantIdFromRequest, respondWithError, respondWithSuccess, recordMessage, calculateCampaignCost } from '@/lib/engagement';

const supabase = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL || '',
  process.env.SUPABASE_SERVICE_ROLE_KEY || ''
);

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  const tenantId = await getTenantIdFromRequest(req);
  if (!tenantId) return respondWithError(res, 401, 'Unauthorized');

  const { id } = req.query;

  try {
    switch (req.method) {
      case 'POST':
        if (id === undefined) {
          return createCampaign(req, res, tenantId);
        } else if (req.url?.includes('/send')) {
          return sendCampaign(req, res, tenantId, String(id));
        }
        break;

      case 'GET':
        if (id === undefined) {
          return listCampaigns(req, res, tenantId);
        } else {
          return getCampaign(req, res, tenantId, String(id));
        }
        break;

      case 'PUT':
        return updateCampaign(req, res, tenantId, String(id));

      case 'DELETE':
        return deleteCampaign(req, res, tenantId, String(id));
    }

    res.status(405).json({ error: 'Method not allowed' });
  } catch (error) {
    console.error('Campaign API error:', error);
    respondWithError(res, 500, 'Internal server error');
  }
}

async function createCampaign(req: NextApiRequest, res: NextApiResponse, tenantId: string) {
  const { name, template_id, contacts, scheduled_for } = req.body;

  if (!name || !template_id) {
    return respondWithError(res, 400, 'Missing required fields: name, template_id');
  }

  const { data, error } = await supabase
    .from('engagement.campaigns')
    .insert({
      tenant_id: tenantId,
      name,
      template_id,
      contact_count: Array.isArray(contacts) ? contacts.length : 0,
      scheduled_for,
      status: 'draft',
      created_at: new Date().toISOString(),
    })
    .select()
    .single();

  if (error) return respondWithError(res, 400, error.message);
  respondWithSuccess(res, data);
}

async function listCampaigns(req: NextApiRequest, res: NextApiResponse, tenantId: string) {
  const { limit = 50, offset = 0 } = req.query;

  const { data, error } = await supabase
    .from('engagement.campaigns')
    .select('*')
    .eq('tenant_id', tenantId)
    .order('created_at', { ascending: false })
    .range(Number(offset), Number(offset) + Number(limit) - 1);

  if (error) return respondWithError(res, 400, error.message);
  respondWithSuccess(res, data);
}

async function getCampaign(req: NextApiRequest, res: NextApiResponse, tenantId: string, id: string) {
  const { data, error } = await supabase
    .from('engagement.campaigns')
    .select('*')
    .eq('tenant_id', tenantId)
    .eq('id', id)
    .single();

  if (error) return respondWithError(res, 404, 'Campaign not found');
  respondWithSuccess(res, data);
}

async function updateCampaign(req: NextApiRequest, res: NextApiResponse, tenantId: string, id: string) {
  const { name, status, scheduled_for } = req.body;

  const { data, error } = await supabase
    .from('engagement.campaigns')
    .update({ name, status, scheduled_for })
    .eq('tenant_id', tenantId)
    .eq('id', id)
    .select()
    .single();

  if (error) return respondWithError(res, 400, error.message);
  respondWithSuccess(res, data);
}

async function deleteCampaign(req: NextApiRequest, res: NextApiResponse, tenantId: string, id: string) {
  const { error } = await supabase
    .from('engagement.campaigns')
    .delete()
    .eq('tenant_id', tenantId)
    .eq('id', id);

  if (error) return respondWithError(res, 400, error.message);
  respondWithSuccess(res, { success: true });
}

async function sendCampaign(req: NextApiRequest, res: NextApiResponse, tenantId: string, id: string) {
  const { data: campaign, error: campaignError } = await supabase
    .from('engagement.campaigns')
    .select('*')
    .eq('tenant_id', tenantId)
    .eq('id', id)
    .single();

  if (campaignError) return respondWithError(res, 404, 'Campaign not found');

  const { data: contacts, error: contactsError } = await supabase
    .from('engagement.contacts')
    .select('*')
    .eq('tenant_id', tenantId)
    .eq('consent_status', 'opted_in');

  if (contactsError) return respondWithError(res, 400, contactsError.message);

  const { data: template } = await supabase
    .from('engagement.templates')
    .select('*')
    .eq('id', campaign.template_id)
    .single();

  if (!template) return respondWithError(res, 404, 'Template not found');

  for (const contact of contacts || []) {
    await recordMessage(tenantId, contact.id, id, template.content, 'whatsapp', 'queued');
  }

  const cost = await calculateCampaignCost(tenantId, id);

  const { error: updateError } = await supabase
    .from('engagement.campaigns')
    .update({ status: 'sent', sent_at: new Date().toISOString(), estimated_cost: cost })
    .eq('id', id);

  if (updateError) return respondWithError(res, 400, updateError.message);

  respondWithSuccess(res, { success: true, messages_queued: (contacts || []).length, cost });
}
