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

    const { data, error } = await supabase.rpc('rpc_predict_violations_90days', {
      p_tenant: tenantId,
      p_company: tenantId,
    });

    if (error) throw error;
    return NextResponse.json(data || []);
  } catch (error) {
    console.error('Error predicting violations:', error);
    return NextResponse.json({ error: 'Failed to predict violations' }, { status: 500 });
  }
}
