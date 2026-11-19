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
    switch (req.method) {
      case 'POST':
        return createTemplate(req, res, tenantId);

      case 'GET':
        if (id === undefined) {
          return listTemplates(req, res, tenantId);
        } else {
          return getTemplate(req, res, tenantId, String(id));
        }
        break;

      case 'PUT':
        return updateTemplate(req, res, tenantId, String(id));

      case 'DELETE':
        return deleteTemplate(req, res, tenantId, String(id));
    }

    res.status(405).json({ error: 'Method not allowed' });
  } catch (error) {
    console.error('Template API error:', error);
    respondWithError(res, 500, 'Internal server error');
  }
}

async function createTemplate(req: NextApiRequest, res: NextApiResponse, tenantId: string) {
  const { name, content, message_type = 'marketing' } = req.body;

  if (!name || !content) {
    return respondWithError(res, 400, 'Missing required fields: name, content');
  }

  const { data, error } = await supabase
    .from('engagement.templates')
    .insert({
      tenant_id: tenantId,
      name,
      content,
      message_type,
      created_at: new Date().toISOString(),
    })
    .select()
    .single();

  if (error) return respondWithError(res, 400, error.message);
  respondWithSuccess(res, data);
}

async function listTemplates(req: NextApiRequest, res: NextApiResponse, tenantId: string) {
  const { limit = 50, offset = 0, message_type } = req.query;

  let query = supabase
    .from('engagement.templates')
    .select('*')
    .eq('tenant_id', tenantId);

  if (message_type) {
    query = query.eq('message_type', message_type);
  }

  const { data, error } = await query
    .order('created_at', { ascending: false })
    .range(Number(offset), Number(offset) + Number(limit) - 1);

  if (error) return respondWithError(res, 400, error.message);
  respondWithSuccess(res, data);
}

async function getTemplate(req: NextApiRequest, res: NextApiResponse, tenantId: string, id: string) {
  const { data, error } = await supabase
    .from('engagement.templates')
    .select('*')
    .eq('tenant_id', tenantId)
    .eq('id', id)
    .single();

  if (error) return respondWithError(res, 404, 'Template not found');
  respondWithSuccess(res, data);
}

async function updateTemplate(req: NextApiRequest, res: NextApiResponse, tenantId: string, id: string) {
  const { name, content, message_type } = req.body;

  const updateData: any = {};
  if (name !== undefined) updateData.name = name;
  if (content !== undefined) updateData.content = content;
  if (message_type !== undefined) updateData.message_type = message_type;

  const { data, error } = await supabase
    .from('engagement.templates')
    .update(updateData)
    .eq('tenant_id', tenantId)
    .eq('id', id)
    .select()
    .single();

  if (error) return respondWithError(res, 400, error.message);
  respondWithSuccess(res, data);
}

async function deleteTemplate(req: NextApiRequest, res: NextApiResponse, tenantId: string, id: string) {
  const { error } = await supabase
    .from('engagement.templates')
    .delete()
    .eq('tenant_id', tenantId)
    .eq('id', id);

  if (error) return respondWithError(res, 400, error.message);
  respondWithSuccess(res, { success: true });
}
