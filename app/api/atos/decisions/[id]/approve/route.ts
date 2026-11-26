// ATOS Phase 1: Owner Approve/Reject Decision
// POST /api/atos/decisions/[id]/approve

import { createServerClient } from '@supabase/ssr';
import { cookies } from 'next/headers';
import { NextRequest, NextResponse } from 'next/server';

export async function POST(
  req: NextRequest,
  { params }: { params: { id: string } }
) {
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

    const body = await req.json();
    const { action = 'approve', override_reason } = body;

    if (!['approve', 'reject', 'override_approve', 'override_reject'].includes(action)) {
      return NextResponse.json(
        { error: 'Invalid action' },
        { status: 400 }
      );
    }

    // Call owner decision action RPC
    const { data, error } = await supabase.rpc(
      'atos_owner_decision_action',
      {
        p_decision_id: params.id,
        p_action: action,
        p_override_reason: override_reason,
      }
    );

    if (error) {
      console.error('Decision action error:', error);
      return NextResponse.json(
        { error: 'Failed to process decision' },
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
