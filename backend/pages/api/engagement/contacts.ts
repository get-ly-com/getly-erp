import { NextApiRequest, NextApiResponse } from 'next';
import { createClient } from '@supabase/supabase-js';
import { getTenantIdFromRequest, respondWithError, respondWithSuccess, validatePhoneNumber, formatPhoneNumber } from '@/lib/engagement';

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
        if (req.url?.includes('/import')) {
          return importContacts(req, res, tenantId);
        }
        return createContact(req, res, tenantId);

      case 'GET':
        if (id === undefined) {
          return listContacts(req, res, tenantId);
        } else {
          return getContact(req, res, tenantId, String(id));
        }
        break;

      case 'PUT':
        return updateContact(req, res, tenantId, String(id));

      case 'DELETE':
        return deleteContact(req, res, tenantId, String(id));
    }

    res.status(405).json({ error: 'Method not allowed' });
  } catch (error) {
    console.error('Contact API error:', error);
    respondWithError(res, 500, 'Internal server error');
  }
}

async function createContact(req: NextApiRequest, res: NextApiResponse, tenantId: string) {
  const { phone, name, email, metadata } = req.body;

  if (!phone) return respondWithError(res, 400, 'Phone number required');

  if (!validatePhoneNumber(phone)) {
    return respondWithError(res, 400, 'Invalid phone number format');
  }

  const { data, error } = await supabase
    .from('engagement.contacts')
    .insert({
      tenant_id: tenantId,
      phone: formatPhoneNumber(phone),
      name,
      email,
      metadata,
      consent_status: 'opted_in',
      created_at: new Date().toISOString(),
    })
    .select()
    .single();

  if (error) return respondWithError(res, 400, error.message);
  respondWithSuccess(res, data);
}

async function listContacts(req: NextApiRequest, res: NextApiResponse, tenantId: string) {
  const { limit = 50, offset = 0, consent_status } = req.query;

  let query = supabase
    .from('engagement.contacts')
    .select('*')
    .eq('tenant_id', tenantId);

  if (consent_status) {
    query = query.eq('consent_status', consent_status);
  }

  const { data, error } = await query
    .order('created_at', { ascending: false })
    .range(Number(offset), Number(offset) + Number(limit) - 1);

  if (error) return respondWithError(res, 400, error.message);
  respondWithSuccess(res, data);
}

async function getContact(req: NextApiRequest, res: NextApiResponse, tenantId: string, id: string) {
  const { data, error } = await supabase
    .from('engagement.contacts')
    .select('*')
    .eq('tenant_id', tenantId)
    .eq('id', id)
    .single();

  if (error) return respondWithError(res, 404, 'Contact not found');
  respondWithSuccess(res, data);
}

async function updateContact(req: NextApiRequest, res: NextApiResponse, tenantId: string, id: string) {
  const { phone, name, email, consent_status, metadata } = req.body;

  if (phone && !validatePhoneNumber(phone)) {
    return respondWithError(res, 400, 'Invalid phone number format');
  }

  const updateData: any = {};
  if (phone) updateData.phone = formatPhoneNumber(phone);
  if (name !== undefined) updateData.name = name;
  if (email !== undefined) updateData.email = email;
  if (consent_status !== undefined) updateData.consent_status = consent_status;
  if (metadata !== undefined) updateData.metadata = metadata;

  const { data, error } = await supabase
    .from('engagement.contacts')
    .update(updateData)
    .eq('tenant_id', tenantId)
    .eq('id', id)
    .select()
    .single();

  if (error) return respondWithError(res, 400, error.message);
  respondWithSuccess(res, data);
}

async function deleteContact(req: NextApiRequest, res: NextApiResponse, tenantId: string, id: string) {
  const { error } = await supabase
    .from('engagement.contacts')
    .delete()
    .eq('tenant_id', tenantId)
    .eq('id', id);

  if (error) return respondWithError(res, 400, error.message);
  respondWithSuccess(res, { success: true });
}

async function importContacts(req: NextApiRequest, res: NextApiResponse, tenantId: string) {
  const { contacts } = req.body;

  if (!Array.isArray(contacts) || contacts.length === 0) {
    return respondWithError(res, 400, 'contacts array required and must not be empty');
  }

  const validated = contacts.filter(c => {
    if (!c.phone) return false;
    return validatePhoneNumber(c.phone);
  }).map(c => ({
    tenant_id: tenantId,
    phone: formatPhoneNumber(c.phone),
    name: c.name || null,
    email: c.email || null,
    metadata: c.metadata || null,
    consent_status: c.consent_status || 'opted_in',
    created_at: new Date().toISOString(),
  }));

  if (validated.length === 0) {
    return respondWithError(res, 400, 'No valid contacts to import');
  }

  const { data, error } = await supabase
    .from('engagement.contacts')
    .insert(validated)
    .select();

  if (error) return respondWithError(res, 400, error.message);

  respondWithSuccess(res, {
    imported: data?.length || 0,
    total: contacts.length,
    skipped: contacts.length - (data?.length || 0),
    data,
  });
}
