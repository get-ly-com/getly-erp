import { NextRequest, NextResponse } from 'next/server';
import { supabase } from '@/lib/supabase';
import { getCurrentTenant } from '@/lib/auth';

// Public endpoint for form submissions (no auth required)
export async function POST(req: NextRequest) {
  try {
    const body = await req.json();
    const { form_id, landing_page_id, data, email, phone } = body;

    if (!form_id || !data) {
      return NextResponse.json({ error: 'Missing required fields' }, { status: 400 });
    }

    // Get tenant_id from form
    const { data: form, error: formError } = await supabase
      .from('forms')
      .select('tenant_id')
      .eq('id', form_id)
      .single();

    if (formError) {
      return NextResponse.json({ error: 'Form not found' }, { status: 404 });
    }

    // Extract UTM params and device info from request headers
    const utm_params = {
      source: req.nextUrl.searchParams.get('utm_source'),
      medium: req.nextUrl.searchParams.get('utm_medium'),
      campaign: req.nextUrl.searchParams.get('utm_campaign'),
      content: req.nextUrl.searchParams.get('utm_content'),
      term: req.nextUrl.searchParams.get('utm_term'),
    };

    const device_info = {
      user_agent: req.headers.get('user-agent'),
    };

    const ip_address = req.headers.get('x-forwarded-for') ||
                      req.headers.get('x-real-ip') ||
                      'unknown';

    const referrer = req.headers.get('referer') || '';

    // Create form submission
    const { data: submission, error: submitError } = await supabase
      .from('form_submissions')
      .insert([{
        tenant_id: form.tenant_id,
        form_id,
        landing_page_id,
        data,
        email,
        phone,
        utm_params: Object.fromEntries(
          Object.entries(utm_params).filter(([_, v]) => v !== null)
        ),
        device_info,
        ip_address,
        referrer,
      }])
      .select()
      .single();

    if (submitError) {
      return NextResponse.json({ error: submitError.message }, { status: 500 });
    }

    // Send webhook if configured
    if (form.webhook_url) {
      try {
        await fetch(form.webhook_url, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            event: 'form_submission',
            submission,
            timestamp: new Date().toISOString(),
          }),
        });
      } catch (err) {
        console.error('Webhook error:', err);
        // Don't fail the submission if webhook fails
      }
    }

    return NextResponse.json(submission, { status: 201 });
  } catch (err) {
    console.error('Form submission error:', err);
    return NextResponse.json({ error: 'Internal server error' }, { status: 500 });
  }
}

// Authenticated endpoint for viewing submissions
export async function GET(req: NextRequest) {
  try {
    const tenant = await getCurrentTenant(req);
    if (!tenant) return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });

    const { searchParams } = new URL(req.url);
    const form_id = searchParams.get('form_id');
    const landing_page_id = searchParams.get('landing_page_id');
    const status = searchParams.get('status');

    let query = supabase
      .from('form_submissions')
      .select('*')
      .eq('tenant_id', tenant.id)
      .order('created_at', { ascending: false });

    if (form_id) query = query.eq('form_id', form_id);
    if (landing_page_id) query = query.eq('landing_page_id', landing_page_id);
    if (status) query = query.eq('status', status);

    const { data, error } = await query;

    if (error) return NextResponse.json({ error: error.message }, { status: 500 });
    return NextResponse.json(data);
  } catch (err) {
    return NextResponse.json({ error: 'Internal server error' }, { status: 500 });
  }
}

// Update submission status
export async function PATCH(req: NextRequest) {
  try {
    const tenant = await getCurrentTenant(req);
    if (!tenant) return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });

    const { searchParams } = new URL(req.url);
    const id = searchParams.get('id');
    if (!id) return NextResponse.json({ error: 'ID required' }, { status: 400 });

    const body = await req.json();

    // Verify ownership
    const { data: submission } = await supabase
      .from('form_submissions')
      .select('id')
      .eq('id', id)
      .eq('tenant_id', tenant.id)
      .single();

    if (!submission) {
      return NextResponse.json({ error: 'Not found' }, { status: 404 });
    }

    const { data, error } = await supabase
      .from('form_submissions')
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
