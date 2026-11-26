// Manufacturing Grid API: Batch Processing
// POST: Run autonomous batch processing

import { createClient } from '@supabase/supabase-js';
import { NextRequest, NextResponse } from 'next/server';

const supabase = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL!,
  process.env.SUPABASE_SERVICE_ROLE_KEY!
);

export async function POST(request: NextRequest) {
  try {
    const body = await request.json();
    const { tenant_id, batch_size = 100 } = body;

    if (!tenant_id) {
      return NextResponse.json({ error: 'tenant_id required' }, { status: 400 });
    }

    // Run batch processing
    const { data, error } = await supabase.rpc('batch_process_orders', {
      p_tenant_id: tenant_id,
      p_batch_size: batch_size,
    });

    if (error) throw error;

    // Update network metrics
    const { data: orders } = await supabase
      .from('mfg.orders')
      .select('*')
      .eq('tenant_id', tenant_id)
      .in('status', ['ordered', 'production', 'shipping']);

    const totalOrders = orders?.length || 0;
    const totalValue = orders?.reduce((sum: number, o: any) => sum + (o.total_value || 0), 0) || 0;
    const avgScore = orders && orders.length > 0
      ? orders.reduce((sum: number, o: any) => sum + (o.routing_score || 0), 0) / orders.length
      : 0;

    const { data: makers } = await supabase
      .from('mfg.makers')
      .select('*')
      .eq('tenant_id', tenant_id)
      .eq('is_active', true);

    const { data: hubs } = await supabase
      .from('mfg.hubs')
      .select('*')
      .eq('tenant_id', tenant_id)
      .eq('is_operational', true);

    // Update or insert metrics
    await supabase
      .from('mfg.network_metrics')
      .upsert([
        {
          tenant_id,
          metric_date: new Date().toISOString().split('T')[0],
          total_orders_count: totalOrders,
          total_order_value: totalValue,
          avg_routing_quality_score: avgScore,
          avg_production_lead_time: 10,
          on_time_delivery_pct: 95.0,
          avg_margin_pct: 3.0,
          total_financing_value: totalValue * 1.015,
          active_makers: makers?.length || 0,
          active_hubs: hubs?.length || 0,
        },
      ]);

    return NextResponse.json({
      success: true,
      batch_result: data?.[0],
      network_stats: {
        total_orders: totalOrders,
        total_value: totalValue,
        avg_routing_score: avgScore,
        active_makers: makers?.length || 0,
        active_hubs: hubs?.length || 0,
      },
    });
  } catch (error) {
    return NextResponse.json({ error: String(error) }, { status: 500 });
  }
}
