import { createRouteHandlerClient } from '@supabase/auth-helpers-nextjs';
import { cookies } from 'next/headers';
import { NextRequest, NextResponse } from 'next/server';

// POST /api/scheduler/market/opportunities
// Detect and bid on market opportunities autonomously
export async function POST(request: NextRequest) {
  try {
    const supabase = createRouteHandlerClient({ cookies });
    const { industry_id } = await request.json();
    const { data: { user } } = await supabase.auth.getUser();

    if (!user) return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });

    const { data: tenant } = await supabase
      .from('auth.tenants')
      .select('id')
      .eq('owner_id', user.id)
      .single();

    if (!tenant) return NextResponse.json({ error: 'Tenant not found' }, { status: 404 });

    // Detect opportunities
    const { data: opportunities, error } = await supabase.rpc(
      'scheduler.detect_market_opportunities',
      {
        p_tenant_id: tenant.id,
        p_industry_id: industry_id || null,
      }
    );

    if (error) {
      return NextResponse.json({ error: error.message }, { status: 400 });
    }

    // For each opportunity that we can bid on, create an autonomous bid
    const { data: opportunities_list } = await supabase
      .from('scheduler.market_opportunities')
      .select('*')
      .eq('tenant_id', tenant.id)
      .eq('can_bid', true)
      .eq('bid_submitted', false)
      .order('demand_signal_strength', { ascending: false })
      .limit(5);

    const bids = [];
    for (const opp of opportunities_list || []) {
      // Calculate bid automatically
      const bid_price = opp.estimated_market_size * 0.9; // Undercut slightly
      const bid_margin = opp.recommended_margin_percent;

      const { data: bid_result } = await supabase
        .from('scheduler.autonomous_bids')
        .insert({
          tenant_id: tenant.id,
          opportunity_id: opp.id,
          bid_volume: opp.estimated_additional_demand,
          bid_price,
          bid_margin_percent: bid_margin,
          submitted_at: new Date().toISOString(),
          confidence_score: opp.demand_signal_strength * 0.95,
          rule_basis: { detected: true },
        })
        .select()
        .single();

      // Update opportunity
      await supabase
        .from('scheduler.market_opportunities')
        .update({ bid_submitted: true })
        .eq('id', opp.id);

      bids.push(bid_result);
    }

    return NextResponse.json({
      status: 'success',
      opportunities_found: opportunities.opportunities_found,
      bids_submitted: bids.length,
      bids,
    });
  } catch (error: any) {
    console.error('Market opportunities error:', error);
    return NextResponse.json(
      { error: error.message || 'Internal server error' },
      { status: 500 }
    );
  }
}

// GET /api/scheduler/market/opportunities
// Get open opportunities and bid status
export async function GET(request: NextRequest) {
  try {
    const supabase = createRouteHandlerClient({ cookies });
    const { data: { user } } = await supabase.auth.getUser();

    if (!user) return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });

    const { data: tenant } = await supabase
      .from('auth.tenants')
      .select('id')
      .eq('owner_id', user.id)
      .single();

    // Get open opportunities
    const { data: opportunities } = await supabase
      .from('scheduler.market_opportunities')
      .select('*')
      .eq('tenant_id', tenant.id)
      .order('demand_signal_strength', { ascending: false });

    // Get bids and their outcomes
    const { data: bids } = await supabase
      .from('scheduler.autonomous_bids')
      .select('*')
      .eq('tenant_id', tenant.id)
      .order('submitted_at', { ascending: false });

    // Calculate stats
    const bid_stats = {
      total_bids: bids?.length || 0,
      won: bids?.filter(b => b.won)?.length || 0,
      pending: bids?.filter(b => !b.won && !b.won_at)?.length || 0,
      win_rate: bids && bids.length > 0
        ? (bids.filter(b => b.won).length / bids.length * 100).toFixed(1)
        : 0,
      total_won_volume: bids
        ?.filter(b => b.won)
        ?.reduce((sum, b) => sum + (b.won_volume || 0), 0) || 0,
    };

    return NextResponse.json({
      opportunities: opportunities || [],
      bids: bids || [],
      statistics: bid_stats,
    });
  } catch (error: any) {
    return NextResponse.json(
      { error: error.message || 'Internal server error' },
      { status: 500 }
    );
  }
}
