import { NextRequest, NextResponse } from 'next/server';
import { supabase } from '@/lib/supabase';
import { getCurrentTenant } from '@/lib/auth';

export async function GET(req: NextRequest) {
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

export async function POST(req: NextRequest) {
  try {
    const tenant = await getCurrentTenant(req);
    if (!tenant) return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });

    const body = await req.json();
    const { name, description, fields = [] } = body;

    if (!name) {
      return NextResponse.json({ error: 'Name is required' }, { status: 400 });
    }

    // Create form
    const { data: form, error: formError } = await supabase
      .from('forms')
      .insert([{
        tenant_id: tenant.id,
        name,
        description,
        button_label: body.button_label || 'Submit',
        button_color: body.button_color || '#000000',
        created_by: tenant.user_id,
      }])
      .select()
      .single();

    if (formError) return NextResponse.json({ error: formError.message }, { status: 500 });

    // Create form fields if provided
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

      if (fieldsError) return NextResponse.json({ error: fieldsError.message }, { status: 500 });
      return NextResponse.json({ ...form, fields: createdFields }, { status: 201 });
    }

    return NextResponse.json({ ...form, fields: [] }, { status: 201 });
  } catch (err) {
    return NextResponse.json({ error: 'Internal server error' }, { status: 500 });
  }
}

export async function PATCH(req: NextRequest) {
  try {
    const tenant = await getCurrentTenant(req);
    if (!tenant) return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });

    const { searchParams } = new URL(req.url);
    const id = searchParams.get('id');
    if (!id) return NextResponse.json({ error: 'ID required' }, { status: 400 });

    const body = await req.json();

    // Verify ownership
    const { data: form } = await supabase
      .from('forms')
      .select('id')
      .eq('id', id)
      .eq('tenant_id', tenant.id)
      .single();

    if (!form) {
      return NextResponse.json({ error: 'Not found' }, { status: 404 });
    }

    const { data, error } = await supabase
      .from('forms')
      .update({ ...body, updated_at: new Date().toISOString() })
      .eq('id', id)
      .select()
      .single();

    if (error) return NextResponse.json({ error: error.message }, { status: 500 });
    return NextResponse.json(data);
  } catch (err) {
    return NextResponse.json({ error: 'Internal server error' }, { status: 500 });
  }
}

export async function DELETE(req: NextRequest) {
  try {
    const tenant = await getCurrentTenant(req);
    if (!tenant) return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });

    const { searchParams } = new URL(req.url);
    const id = searchParams.get('id');
    if (!id) return NextResponse.json({ error: 'ID required' }, { status: 400 });

    // Verify ownership
    const { data: form } = await supabase
      .from('forms')
      .select('id')
      .eq('id', id)
      .eq('tenant_id', tenant.id)
      .single();

    if (!form) {
      return NextResponse.json({ error: 'Not found' }, { status: 404 });
    }

    const { error } = await supabase
      .from('forms')
      .delete()
      .eq('id', id);

    if (error) return NextResponse.json({ error: error.message }, { status: 500 });
    return NextResponse.json({ success: true });
  } catch (err) {
    return NextResponse.json({ error: 'Internal server error' }, { status: 500 });
  }
}
