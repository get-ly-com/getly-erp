import { createRouteHandlerClient } from '@supabase/auth-helpers-nextjs';
import { cookies } from 'next/headers';
import { NextRequest, NextResponse } from 'next/server';

// POST /api/scheduler/autonomous/reschedule
// Run autonomous rescheduling for all active guarantees
export async function POST(request: NextRequest) {
  try {
    const supabase = createRouteHandlerClient({ cookies });
    const { data: { user } } = await supabase.auth.getUser();

    if (!user) return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });

    const { data: tenant } = await supabase
      .from('auth.tenants')
      .select('id')
      .eq('owner_id', user.id)
      .single();

    if (!tenant) return NextResponse.json({ error: 'Tenant not found' }, { status: 404 });

    // Trigger autonomous reschedule
    const { data, error } = await supabase.rpc(
      'scheduler.autonomous_reschedule'
    );

    if (error) {
      return NextResponse.json({ error: error.message }, { status: 400 });
    }

    // Log decision
    await supabase
      .from('scheduler.autonomous_decisions')
      .insert({
        tenant_id: tenant.id,
        decision_type: 'batch_reschedule',
        recommended_action: `Autonomous reschedule run: ${data.rescheduled_count} rescheduled, ${data.margin_protected} margin protected`,
        confidence_score: 0.9,
        reasoning: { batch_run: true, timestamp: new Date().toISOString() },
        executed: true,
        executed_by: 'autonomous',
        executed_at: new Date().toISOString(),
      });

    return NextResponse.json({
      status: 'success',
      rescheduled: data.rescheduled_count,
      margin_protected: data.margin_protected,
      decisions: data.decisions,
    });
  } catch (error: any) {
    console.error('Reschedule error:', error);
    return NextResponse.json(
      { error: error.message || 'Internal server error' },
      { status: 500 }
    );
  }
}

// GET /api/scheduler/autonomous/reschedule/status
// Get rescheduling statistics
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

    // Get recent decisions
    const { data: decisions, error } = await supabase
      .from('scheduler.autonomous_decisions')
      .select('*')
      .eq('tenant_id', tenant.id)
      .eq('decision_type', 'margin_protect')
      .order('created_at', { ascending: false })
      .limit(10);

    if (error) {
      return NextResponse.json({ error: error.message }, { status: 400 });
    }

    return NextResponse.json({
      recent_reschedules: decisions,
      count: decisions?.length || 0,
    });
  } catch (error: any) {
    return NextResponse.json(
      { error: error.message || 'Internal server error' },
      { status: 500 }
    );
  }
}
