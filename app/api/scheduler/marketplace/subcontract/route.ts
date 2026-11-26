import { createRouteHandlerClient } from '@supabase/auth-helpers-nextjs';
import { cookies } from 'next/headers';
import { NextRequest, NextResponse } from 'next/server';

// POST /api/scheduler/marketplace/subcontract
// Find optimal subcontractor and create subcontract
export async function POST(request: NextRequest) {
  try {
    const supabase = createRouteHandlerClient({ cookies });
    const { guarantee_id } = await request.json();
    const { data: { user } } = await supabase.auth.getUser();

    if (!user) return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });

    const { data: tenant } = await supabase
      .from('auth.tenants')
      .select('id')
      .eq('owner_id', user.id)
      .single();

    if (!tenant) return NextResponse.json({ error: 'Tenant not found' }, { status: 404 });

    // Find optimal subcontractor
    const { data: subcontract_result, error } = await supabase.rpc(
      'scheduler.find_optimal_subcontractor',
      {
        p_tenant_id: tenant.id,
        p_guarantee_id: guarantee_id,
      }
    );

    if (error) {
      return NextResponse.json({ error: error.message }, { status: 400 });
    }

    // Update guarantee to show it's being subcontracted
    await supabase
      .from('scheduler.guarantees')
      .update({ status: 'subcontracted' })
      .eq('id', guarantee_id);

    // Log decision
    await supabase
      .from('scheduler.autonomous_decisions')
      .insert({
        tenant_id: tenant.id,
        guarantee_id,
        decision_type: 'subcontract',
        recommended_action: `Subcontracted to marketplace provider for optimal margin`,
        confidence_score: 0.85,
        reasoning: subcontract_result,
        executed: true,
        executed_by: 'autonomous',
        executed_at: new Date().toISOString(),
      });

    return NextResponse.json(subcontract_result);
  } catch (error: any) {
    console.error('Subcontracting error:', error);
    return NextResponse.json(
      { error: error.message || 'Internal server error' },
      { status: 500 }
    );
  }
}

// GET /api/scheduler/marketplace/providers
// List marketplace providers
export async function GET(request: NextRequest) {
  try {
    const supabase = createRouteHandlerClient({ cookies });
    const { searchParams } = new URL(request.url);
    const industry_id = searchParams.get('industry_id');

    const { data: { user } } = await supabase.auth.getUser();
    if (!user) return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });

    const { data: tenant } = await supabase
      .from('auth.tenants')
      .select('id')
      .eq('owner_id', user.id)
      .single();

    // Get providers
    let query = supabase
      .from('scheduler.marketplace_providers')
      .select('*')
      .eq('tenant_id', tenant.id)
      .eq('verified', true)
      .eq('active', true)
      .order('reliability_score', { ascending: false });

    if (industry_id) {
      query = query.eq('industry_id', parseInt(industry_id));
    }

    const { data: providers, error } = await query;

    if (error) {
      return NextResponse.json({ error: error.message }, { status: 400 });
    }

    // Calculate provider stats
    const { data: subcontracts } = await supabase
      .from('scheduler.marketplace_subcontracts')
      .select('*')
      .eq('tenant_id', tenant.id);

    const stats = providers?.map(provider => {
      const provider_subcontracts = subcontracts?.filter(
        s => s.marketplace_provider_id === provider.id
      ) || [];

      const completed = provider_subcontracts.filter(
        s => s.status === 'completed'
      );

      return {
        ...provider,
        total_subcontracts: provider_subcontracts.length,
        completed_subcontracts: completed.length,
        success_rate: completed.length > 0
          ? (completed.filter(s => s.delivered_on_time)?.length / completed.length * 100).toFixed(1)
          : 'N/A',
        total_earned_margin: provider_subcontracts.reduce(
          (sum, s) => sum + (s.our_margin_on_this_subcontract || 0),
          0
        ),
      };
    }) || [];

    return NextResponse.json({
      providers: stats,
      count: stats.length,
    });
  } catch (error: any) {
    return NextResponse.json(
      { error: error.message || 'Internal server error' },
      { status: 500 }
    );
  }
}
