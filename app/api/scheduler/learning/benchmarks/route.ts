import { createRouteHandlerClient } from '@supabase/auth-helpers-nextjs';
import { cookies } from 'next/headers';
import { NextRequest, NextResponse } from 'next/server';

// POST /api/scheduler/learning/benchmarks
// Calculate benchmarks for an industry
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

    // Calculate benchmarks
    const { data, error } = await supabase.rpc(
      'scheduler.calculate_industry_benchmarks',
      {
        p_tenant_id: tenant.id,
        p_industry_id: industry_id,
      }
    );

    if (error) {
      return NextResponse.json({ error: error.message }, { status: 400 });
    }

    // Extract patterns and create rules
    const patterns = extractPatterns(data);

    // Store learned rules
    for (const pattern of patterns) {
      await supabase
        .from('scheduler.learned_rules')
        .insert({
          source_industry_id: industry_id,
          rule_condition: pattern.condition,
          rule_action: pattern.action,
          confidence_score: pattern.confidence,
          sample_count: data.sample_count,
          transferred_from_industries: [industry_id],
          transferred_to_industries: [],
          active: true,
        });
    }

    return NextResponse.json({
      status: 'success',
      benchmark: data,
      patterns_learned: patterns.length,
      patterns,
    });
  } catch (error: any) {
    console.error('Learning error:', error);
    return NextResponse.json(
      { error: error.message || 'Internal server error' },
      { status: 500 }
    );
  }
}

// GET /api/scheduler/learning/benchmarks?industry_id=...
// Get benchmarks for an industry
export async function GET(request: NextRequest) {
  try {
    const supabase = createRouteHandlerClient({ cookies });
    const { searchParams } = new URL(request.url);
    const industry_id = parseInt(searchParams.get('industry_id') || '1');

    const { data: { user } } = await supabase.auth.getUser();
    if (!user) return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });

    const { data: tenant } = await supabase
      .from('auth.tenants')
      .select('id')
      .eq('owner_id', user.id)
      .single();

    // Get benchmarks
    const { data: benchmarks, error } = await supabase
      .from('scheduler.industry_benchmarks')
      .select('*')
      .eq('tenant_id', tenant.id)
      .eq('industry_id', industry_id)
      .single();

    if (error) {
      return NextResponse.json({ error: error.message }, { status: 400 });
    }

    // Get learned rules
    const { data: rules } = await supabase
      .from('scheduler.learned_rules')
      .select('*')
      .contains('transferred_from_industries', [industry_id])
      .order('confidence_score', { ascending: false });

    return NextResponse.json({
      benchmark: benchmarks,
      rules: rules || [],
    });
  } catch (error: any) {
    return NextResponse.json(
      { error: error.message || 'Internal server error' },
      { status: 500 }
    );
  }
}

function extractPatterns(benchmark: any) {
  const patterns = [];

  // Pattern 1: Speed variance means we can optimize
  if (benchmark.speed_variance > 15) {
    patterns.push({
      condition: 'speed_variance > 15%',
      action: 'increase_buffer_time_by_15%',
      confidence: 0.8,
      business_impact: 'Prevents rush orders from missing deadlines',
    });
  }

  // Pattern 2: Low on-time means we need more resources
  if (benchmark.on_time_percent < 85) {
    patterns.push({
      condition: 'on_time_delivery < 85%',
      action: 'hire_additional_resource_or_reduce_max_orders',
      confidence: 0.9,
      business_impact: `Current on-time is ${benchmark.on_time_percent}%, target 95%`,
    });
  }

  // Pattern 3: Margin variance means pricing is risky
  if (benchmark.margin_variance > 20) {
    patterns.push({
      condition: 'margin_variance > 20%',
      action: 'increase_guarantee_premium_to_compensate',
      confidence: 0.75,
      business_impact: 'Stabilize profit margin',
    });
  }

  // Pattern 4: Good satisfaction means we can charge more
  if (benchmark.customer_satisfaction_avg > 4.5) {
    patterns.push({
      condition: 'customer_satisfaction > 4.5',
      action: 'increase_rush_multiplier_by_20%',
      confidence: 0.7,
      business_impact: 'Customers will pay premium for reliability',
    });
  }

  return patterns;
}
