// Manufacturing Grid API: Orders Management
// POST: Create new order, GET: List orders

import { createClient } from '@supabase/supabase-js';
import { NextRequest, NextResponse } from 'next/server';

const supabase = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL!,
  process.env.SUPABASE_SERVICE_ROLE_KEY!
);

export async function GET(request: NextRequest) {
  try {
    const { searchParams } = new URL(request.url);
    const tenantId = searchParams.get('tenant_id');
    const status = searchParams.get('status');

    let query = supabase
      .from('mfg.orders')
      .select('*');

    if (tenantId) {
      query = query.eq('tenant_id', tenantId);
    }

    if (status) {
      query = query.eq('status', status);
    }

    const { data, error } = await query.order('created_at', { ascending: false });

    if (error) throw error;

    return NextResponse.json(data);
  } catch (error) {
    return NextResponse.json({ error: String(error) }, { status: 500 });
  }
}

export async function POST(request: NextRequest) {
  try {
    const body = await request.json();
    const {
      tenant_id,
      buyer_id,
      product_sku,
      quantity,
      destination_country,
      unit_price,
    } = body;

    // Create order
    const { data: order, error: orderError } = await supabase
      .from('mfg.orders')
      .insert([
        {
          tenant_id,
          buyer_id,
          order_number: `ORD-${Date.now()}`,
          product_sku,
          quantity,
          destination_country,
          unit_price: unit_price || 100,
          total_value: (unit_price || 100) * quantity,
          status: 'quote',
        },
      ])
      .select()
      .single();

    if (orderError) throw orderError;

    // Auto-route order
    const { data: routing, error: routingError } = await supabase.rpc(
      'route_order_autonomous',
      {
        p_tenant_id: tenant_id,
        p_order_id: order.id,
        p_product_sku: product_sku,
        p_quantity: quantity,
        p_destination_country: destination_country,
      }
    );

    if (routingError) throw routingError;

    // Calculate dynamic price
    const { data: pricing } = await supabase.rpc('calculate_dynamic_price', {
      p_tenant_id: tenant_id,
      p_order_id: order.id,
      p_base_cost: (unit_price || 100) * quantity,
      p_destination_country: destination_country,
      p_demand_signal: 1.0,
    });

    // Update order with routing and pricing
    if (routing && pricing) {
      await supabase
        .from('mfg.orders')
        .update({
          maker_id: routing[0]?.maker_id,
          hub_id: routing[0]?.hub_id,
          routing_score: routing[0]?.routing_score,
          dynamic_price: pricing[0]?.final_price,
          base_price: (unit_price || 100) * quantity,
          tariff_estimate: pricing[0]?.tariff_adjustment,
          logistics_cost: pricing[0]?.logistics_adjustment,
          margin_pct: pricing[0]?.margin_pct,
          status: 'quote_routed',
        })
        .eq('id', order.id);
    }

    return NextResponse.json({ order, routing: routing?.[0], pricing: pricing?.[0] });
  } catch (error) {
    return NextResponse.json({ error: String(error) }, { status: 500 });
  }
}
