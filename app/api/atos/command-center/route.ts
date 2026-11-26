// ATOS Phase 1: Command Center Mobile Dashboard API
// GET /api/atos/command-center

import { createServerClient } from '@supabase/ssr';
import { cookies } from 'next/headers';
import { NextRequest, NextResponse } from 'next/server';

export async function GET(req: NextRequest) {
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

    // Get tenant from JWT
    const { data: { user }, error: authError } = await supabase.auth.getUser();

    if (authError || !user) {
      return NextResponse.json(
        { error: 'Unauthorized' },
        { status: 401 }
      );
    }

    // Get tenant_id from user metadata
    const tenant_id = user.user_metadata?.tenant_id;

    if (!tenant_id) {
      return NextResponse.json(
        { error: 'No tenant associated with user' },
        { status: 400 }
      );
    }

    // Call ATOS command center RPC
    const { data, error } = await supabase.rpc(
      'atos_get_command_center',
      { p_tenant_id: tenant_id }
    );

    if (error) {
      console.error('ATOS RPC error:', error);
      return NextResponse.json(
        { error: 'Failed to fetch command center data' },
        { status: 500 }
      );
    }

    return NextResponse.json({
      success: true,
      data,
      timestamp: new Date().toISOString(),
    });
  } catch (error) {
    console.error('Command center error:', error);
    return NextResponse.json(
      { error: 'Internal server error' },
      { status: 500 }
    );
  }
}
