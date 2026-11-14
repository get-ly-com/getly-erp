import type { NextApiRequest, NextApiResponse } from 'next';
import { supabase } from '@/lib/supabase';
import { getCurrentTenant } from '@/lib/auth';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  try {
    const tenant = await getCurrentTenant(req);
    if (!tenant) return res.status(401).json({ error: 'Unauthorized' });

    if (req.method === 'GET') {
      return handleGet(res, tenant);
    }
    if (req.method === 'POST') {
      return handlePost(req, res, tenant);
    }
    if (req.method === 'PATCH') {
      return handlePatch(req, res, tenant);
    }
    if (req.method === 'DELETE') {
      return handleDelete(req, res, tenant);
    }

    return res.status(405).json({ error: 'Method not allowed' });
  } catch (err) {
    return res.status(500).json({ error: 'Internal server error' });
  }
}

async function handleGet(res: NextApiResponse, tenant: any) {
  const { id } = res.req.query as { id?: string };

  if (id) {
    const { data: form, error: formError } = await supabase
      .from('forms')
      .select('*')
      .eq('id', id)
      .eq('tenant_id', tenant.id)
      .single();

    if (formError) return res.status(404).json({ error: 'Not found' });

    const { data: fields } = await supabase
      .from('form_fields')
      .select('*')
      .eq('form_id', id)
      .order('order_index', { ascending: true });

    return res.status(200).json({ ...form, fields });
  }

  const { data, error } = await supabase
    .from('forms')
    .select('*')
    .eq('tenant_id', tenant.id)
    .order('created_at', { ascending: false });

  if (error) return res.status(500).json({ error: error.message });
  return res.status(200).json(data);
}

async function handlePost(req: NextApiRequest, res: NextApiResponse, tenant: any) {
  const { name, description, fields = [] } = req.body;

  if (!name) {
    return res.status(400).json({ error: 'Name is required' });
  }

  const { data: form, error: formError } = await supabase
    .from('forms')
    .insert([{
      tenant_id: tenant.id,
      name,
      description,
      button_label: req.body.button_label || 'Submit',
      button_color: req.body.button_color || '#000000',
      created_by: tenant.user_id,
    }])
    .select()
    .single();

  if (formError) return res.status(500).json({ error: formError.message });

  if (fields.length > 0) {
    const fieldsData = fields.map((field: any, index: number) => ({
      form_id: form.id,
      name: field.name,
      label: field.label,
      field_type: field.field_type,
      placeholder: field.placeholder,
      required: field.required || false,
      validation_rules: field.validation_rules || {},
      options: field.options || [],
      order_index: index,
    }));

    const { data: createdFields, error: fieldsError } = await supabase
      .from('form_fields')
      .insert(fieldsData)
      .select();

    if (fieldsError) return res.status(500).json({ error: fieldsError.message });
    return res.status(201).json({ ...form, fields: createdFields });
  }

  return res.status(201).json({ ...form, fields: [] });
}

async function handlePatch(req: NextApiRequest, res: NextApiResponse, tenant: any) {
  const { id } = req.query as { id?: string };
  if (!id) return res.status(400).json({ error: 'ID required' });

  const { data: form } = await supabase
    .from('forms')
    .select('id')
    .eq('id', id)
    .eq('tenant_id', tenant.id)
    .single();

  if (!form) {
    return res.status(404).json({ error: 'Not found' });
  }

  const { data, error } = await supabase
    .from('forms')
    .update({ ...req.body, updated_at: new Date().toISOString() })
    .eq('id', id)
    .select()
    .single();

  if (error) return res.status(500).json({ error: error.message });
  return res.status(200).json(data);
}

async function handleDelete(req: NextApiRequest, res: NextApiResponse, tenant: any) {
  const { id } = req.query as { id?: string };
  if (!id) return res.status(400).json({ error: 'ID required' });

  const { data: form } = await supabase
    .from('forms')
    .select('id')
    .eq('id', id)
    .eq('tenant_id', tenant.id)
    .single();

  if (!form) {
    return res.status(404).json({ error: 'Not found' });
  }

  const { error } = await supabase
    .from('forms')
    .delete()
    .eq('id', id);

  if (error) return res.status(500).json({ error: error.message });
  return res.status(200).json({ success: true });
  try {
    const tenant = await getCurrentTenant(req);
    if (!tenant) return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });

    const { searchParams } = new URL(req.url);
    const id = searchParams.get('id');

    if (id) {
      // Get single form with fields
      const { data: form, error: formError } = await supabase
        .from('forms')
        .select('*')
        .eq('id', id)
        .eq('tenant_id', tenant.id)
        .single();

      if (formError) return NextResponse.json({ error: 'Not found' }, { status: 404 });

      const { data: fields } = await supabase
        .from('form_fields')
        .select('*')
        .eq('form_id', id)
        .order('order_index', { ascending: true });

      return NextResponse.json({ ...form, fields });
    }

    // List all forms
    const { data, error } = await supabase
      .from('forms')
      .select('*')
      .eq('tenant_id', tenant.id)
      .order('created_at', { ascending: false });

    if (error) return NextResponse.json({ error: error.message }, { status: 500 });
    return NextResponse.json(data);
  } catch (err) {
    return NextResponse.json({ error: 'Internal server error' }, { status: 500 });
  }
}

