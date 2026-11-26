// ATOS Phase 1: Create Autonomous Decision
// POST /api/atos/decisions/create

import { createServerClient } from '@supabase/ssr';
import { cookies } from 'next/headers';
import { NextRequest, NextResponse } from 'next/server';

export async function POST(req: NextRequest) {
  try {
    const cookieStore = await cookies();

    const supabase = createServerClient(
      process.env.NEXT_PUBLIC_SUPABASE_URL!,
      process.env.SUPABASE_SERVICE_ROLE_KEY!,
      {
        cookies: {
          getAll: () => cookieStore.getAll(),
        },
      }
    );

    const { data: { user }, error: authError } = await supabase.auth.getUser();

    if (authError || !user) {
      return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
    }

    const tenant_id = user.user_metadata?.tenant_id;
    if (!tenant_id) {
      return NextResponse.json({ error: 'No tenant' }, { status: 400 });
    }

    // Parse request body
    const body = await req.json();
    const {
      trade_id,
      decision_type,
      decision_category,
      decision_json,
      confidence_score,
      reasoning,
      revenue_impact = 0,
      cost_impact = 0,
    } = body;

    // Validate required fields
    if (!trade_id || !decision_type || !decision_category || !confidence_score || !reasoning) {
      return NextResponse.json(
        { error: 'Missing required fields' },
        { status: 400 }
      );
    }

    // Call create decision RPC
    const { data, error } = await supabase.rpc(
      'atos_create_decision',
      {
        p_tenant_id: tenant_id,
        p_trade_id: trade_id,
        p_decision_type: decision_type,
        p_decision_category: decision_category,
        p_decision_json: decision_json,
        p_confidence_score: confidence_score,
        p_reasoning: reasoning,
        p_revenue_impact: revenue_impact,
        p_cost_impact: cost_impact,
        p_created_by: 'api_call',
      }
    );

    if (error) {
      console.error('Create decision error:', error);
      return NextResponse.json(
        { error: 'Failed to create decision' },
        { status: 500 }
      );
    }

    return NextResponse.json({
      success: true,
      data,
      timestamp: new Date().toISOString(),
    });
  } catch (error) {
    console.error('Error:', error);
    return NextResponse.json(
      { error: 'Internal server error' },
      { status: 500 }
    );
  }
}
