import { ENGAGEMENT_API_LIVE, engagementNotReady } from '@/lib/engagement';
import type { NextApiRequest, NextApiResponse } from 'next';
import { supabase } from '@/lib/supabase';
import { getCurrentTenant } from '@/lib/auth';

// Only these columns can be changed by PATCH (never tenant_id, id or created_at)
const EDITABLE = ['status', 'data', 'email', 'phone'];
const editable = (body: any) => Object.fromEntries(EDITABLE.filter((k) => body && body[k] !== undefined).map((k) => [k, body[k]]));

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (!ENGAGEMENT_API_LIVE) return engagementNotReady(res);
  if (req.method === 'POST') {
    return handlePostSubmission(req, res);
  }

  const tenant = await getCurrentTenant(req);
  if (!tenant) return res.status(401).json({ error: 'Unauthorized' });

  if (req.method === 'GET') {
    return handleGet(req, res, tenant);
  }
  if (req.method === 'PATCH') {
    return handlePatch(req, res, tenant);
  }

  return res.status(405).json({ error: 'Method not allowed' });
}

async function handlePostSubmission(req: NextApiRequest, res: NextApiResponse) {
  try {
    const { form_id, landing_page_id, data, email, phone } = req.body;

    if (!form_id || !data) {
      return res.status(400).json({ error: 'Missing required fields' });
    }

    const { data: form } = await supabase
      .from('forms')
      .select('tenant_id')
      .eq('id', form_id)
      .single();

    if (!form) {
      return res.status(404).json({ error: 'Form not found' });
    }

    const utm_params: Record<string, string> = {};
    ['utm_source', 'utm_medium', 'utm_campaign', 'utm_content', 'utm_term'].forEach(p => {
      if (req.query[p]) utm_params[p] = req.query[p] as string;
    });

    const device_info = { user_agent: req.headers['user-agent'] };
    const ip_address = (req.headers['x-forwarded-for'] as string) || 'unknown';
    const referrer = (req.headers['referer'] as string) || '';

    const { data: submission, error: submitError } = await supabase
      .from('form_submissions')
      .insert([{
        tenant_id: form.tenant_id,
        form_id,
        landing_page_id,
        data,
        email,
        phone,
        utm_params,
        device_info,
        ip_address,
        referrer,
      }])
      .select()
      .single();

    if (submitError) {
      return res.status(500).json({ error: submitError.message });
    }

    return res.status(201).json(submission);
  } catch (err) {
    console.error('Form submission error:', err);
    return res.status(500).json({ error: 'Internal server error' });
  }
}

async function handleGet(req: NextApiRequest, res: NextApiResponse, tenant: any) {
  const supabase = tenant.client;
  const { form_id, landing_page_id, status } = req.query;

  let query = supabase
    .from('form_submissions')
    .select('*')
    .eq('tenant_id', tenant.id)
    .order('created_at', { ascending: false });

  if (form_id) query = query.eq('form_id', form_id as string);
  if (landing_page_id) query = query.eq('landing_page_id', landing_page_id as string);
  if (status) query = query.eq('status', status as string);

  const { data, error } = await query;

  if (error) return res.status(500).json({ error: error.message });
  return res.status(200).json(data);
}

async function handlePatch(req: NextApiRequest, res: NextApiResponse, tenant: any) {
  const supabase = tenant.client;
  const { id } = req.query as { id?: string };
  if (!id) return res.status(400).json({ error: 'ID required' });

  const { data: submission } = await supabase
    .from('form_submissions')
    .select('id')
    .eq('id', id)
    .eq('tenant_id', tenant.id)
    .single();

  if (!submission) {
    return res.status(404).json({ error: 'Not found' });
  }

  const { data, error } = await supabase
    .from('form_submissions')
    .update({ ...editable(req.body), updated_at: new Date().toISOString() })
    .eq('id', id)
    .eq('tenant_id', tenant.id)
    .select()
    .single();

  if (error) return res.status(500).json({ error: error.message });
  return res.status(200).json(data);
}
