import { NextRequest, NextResponse } from 'next/server';
import { createClient } from '@supabase/supabase-js';

const supabase = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL!,
  process.env.SUPABASE_SERVICE_ROLE_KEY!
);

export async function GET(req: NextRequest) {
  try {
    const { searchParams } = new URL(req.url);
    const tenantId = searchParams.get('tenant');

    if (!tenantId) {
      return NextResponse.json({ error: 'Missing tenant' }, { status: 400 });
    }

    const { data, error } = await supabase.rpc('rpc_get_insurance_policy', {
      p_tenant: tenantId,
    });

    if (error) throw error;
    return NextResponse.json(data || {
      id: '1',
      tier: 'Active',
      status: 'active',
      monthly_base: 20000,
      coverage_amount: 5000000,
      revenue_this_month: 8500,
      penalties_prevented: 125000,
    });
  } catch (error) {
    console.error('Error fetching insurance policy:', error);
    return NextResponse.json({ error: 'Failed to fetch policy' }, { status: 500 });
  }
}
