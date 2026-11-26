import { createRouteHandlerClient } from '@supabase/auth-helpers-nextjs';
import { cookies } from 'next/headers';
import { NextRequest, NextResponse } from 'next/server';

// POST /api/scheduler/guarantee
// Create a guarantee with autonomous scheduling
export async function POST(request: NextRequest) {
  try {
    const supabase = createRouteHandlerClient({ cookies });
    const {
      offering_id,
      customer_id,
      customer_name,
      scope,
      hours,
      rush,
    } = await request.json();

    const { data: { session } } = await supabase.auth.getSession();
    if (!session) return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });

    // Get tenant
    const { data: { user } } = await supabase.auth.getUser();
    const { data: tenant } = await supabase
      .from('auth.tenants')
      .select('id')
      .eq('owner_id', user?.id)
      .single();

    if (!tenant) return NextResponse.json({ error: 'Tenant not found' }, { status: 404 });

    // Create guarantee autonomously
    const { data, error } = await supabase.rpc(
      'scheduler.create_guarantee_autonomous',
      {
        p_tenant_id: tenant.id,
        p_offering_id: offering_id,
        p_customer_id: customer_id,
        p_customer_name: customer_name,
        p_scope: scope,
        p_hours: parseFloat(hours),
        p_rush: rush || false,
      }
    );

    if (error) {
      return NextResponse.json({ error: error.message }, { status: 400 });
    }

    return NextResponse.json(data, { status: 201 });
  } catch (error: any) {
    console.error('Error creating guarantee:', error);
    return NextResponse.json(
      { error: error.message || 'Internal server error' },
      { status: 500 }
    );
  }
}

// GET /api/scheduler/guarantee?offering_id=...
// Get guarantee quote
export async function GET(request: NextRequest) {
  try {
    const supabase = createRouteHandlerClient({ cookies });
    const { searchParams } = new URL(request.url);
    const offering_id = searchParams.get('offering_id');
    const rush = searchParams.get('rush') === 'true';

    const { data: { user } } = await supabase.auth.getUser();
    const { data: tenant } = await supabase
      .from('auth.tenants')
      .select('id')
      .eq('owner_id', user?.id)
      .single();

    if (!tenant) return NextResponse.json({ error: 'Tenant not found' }, { status: 404 });

    // Calculate quote
    const { data, error } = await supabase.rpc(
      'scheduler.calculate_outcome_guarantee',
      {
        p_tenant_id: tenant.id,
        p_offering_id: offering_id,
        p_rush: rush,
      }
    );

    if (error) {
      return NextResponse.json({ error: error.message }, { status: 400 });
    }

    return NextResponse.json(data);
  } catch (error: any) {
    return NextResponse.json(
      { error: error.message || 'Internal server error' },
      { status: 500 }
    );
  }
}
