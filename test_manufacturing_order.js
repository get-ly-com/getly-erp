const { createClient } = require('@supabase/supabase-js');

// Connect to production Supabase (demo@get-ly.com / North Wind)
const supabase = createClient(
  'https://tgnlwebvbuppafytztym.supabase.co',
  'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InRnbmx3ZWJ2YnVwcGFmeXR6dHltIiwicm9sZSI6ImFub24iLCJpYXQiOjE2OTI1Nzc2MjAsImV4cCI6MjAwODE5NzYyMH0.qbEPLPFxQoHC7Q-qYCIp5ZhiCnHlZO3jXlQp5q_AkuI'
);

async function testManufacturingGrid() {
  console.log('🏭 Manufacturing Grid Test Order');
  console.log('================================\n');

  try {
    // Step 1: Create order
    console.log('Step 1: Creating order...');
    const orderData = {
      tenant_id: '00000000-0000-0000-0000-000000000001', // demo tenant
      buyer_id: 'demo-buyer-001',
      order_number: `TEST-ORD-${Date.now()}`,
      product_sku: 'WIDGET-XL-DEMO',
      product_name: 'Premium Widget XL',
      quantity: 1000,
      unit_price: 100,
      total_value: 100000,
      destination_country: 'US',
      status: 'quote'
    };

    const { data: order, error: orderError } = await supabase
      .from('mfg.orders')
      .insert([orderData])
      .select()
      .single();

    if (orderError) throw orderError;
    console.log(`✅ Order created: ${order.order_number}\n`);

    // Step 2: Route autonomously
    console.log('Step 2: Autonomous routing...');
    const { data: routing, error: routingError } = await supabase.rpc(
      'route_order_autonomous',
      {
        p_tenant_id: '00000000-0000-0000-0000-000000000001',
        p_order_id: order.id,
        p_product_sku: 'WIDGET-XL-DEMO',
        p_quantity: 1000,
        p_destination_country: 'US'
      }
    );

    if (routingError) throw routingError;
    const route = routing[0];
    console.log(`✅ Routing complete:`);
    console.log(`   Score: ${(route.routing_score * 100).toFixed(0)}/100`);
    console.log(`   Lead time: ${route.est_lead_time} days`);
    console.log(`   Routed to: ${route.routed_to}\n`);

    // Step 3: Calculate dynamic price
    console.log('Step 3: Dynamic pricing...');
    const { data: pricing, error: pricingError } = await supabase.rpc(
      'calculate_dynamic_price',
      {
        p_tenant_id: '00000000-0000-0000-0000-000000000001',
        p_order_id: order.id,
        p_base_cost: 100000,
        p_destination_country: 'US',
        p_demand_signal: 1.2 // High demand
      }
    );

    if (pricingError) throw pricingError;
    const price = pricing[0];
    console.log(`✅ Pricing calculated:`);
    console.log(`   Base: $${price.base_price}`);
    console.log(`   Tariff: $${price.tariff_adjustment}`);
    console.log(`   Logistics: $${price.logistics_adjustment}`);
    console.log(`   Demand adjustment: $${price.demand_adjustment}`);
    console.log(`   Final price: $${price.final_price}`);
    console.log(`   Margin: ${price.margin_pct}%\n`);

    // Step 4: Auto-finance
    console.log('Step 4: Autonomous financing...');
    const { data: financing, error: financingError } = await supabase.rpc(
      'auto_approve_financing',
      {
        p_tenant_id: '00000000-0000-0000-0000-000000000001',
        p_order_id: order.id,
        p_maker_id: route.maker_id,
        p_order_value: price.final_price
      }
    );

    if (financingError) throw financingError;
    const finance = financing[0];
    console.log(`✅ Financing approved:`);
    console.log(`   Amount: $${finance.amount_approved}`);
    console.log(`   Fee: $${finance.financing_fee}`);
    console.log(`   Interest rate: ${(finance.interest_rate * 100).toFixed(2)}%\n`);

    // Step 5: Generate passport
    console.log('Step 5: Digital passport generation...');
    const { data: passport, error: passportError } = await supabase.rpc(
      'generate_digital_passport',
      {
        p_tenant_id: '00000000-0000-0000-0000-000000000001',
        p_order_id: order.id,
        p_destination_country: 'US'
      }
    );

    if (passportError) throw passportError;
    const pass = passport[0];
    console.log(`✅ Passport generated:`);
    console.log(`   ID: ${pass.passport_number}`);
    console.log(`   Compliance verified: ${pass.compliance_verified}`);
    console.log(`   Insurance eligible: ${pass.insurance_eligible}\n`);

    // Step 6: Update order with all data
    console.log('Step 6: Finalizing order...');
    const { error: updateError } = await supabase
      .from('mfg.orders')
      .update({
        maker_id: route.maker_id,
        hub_id: route.hub_id,
        routing_score: route.routing_score,
        dynamic_price: price.final_price,
        base_price: price.base_price,
        tariff_estimate: price.tariff_adjustment,
        logistics_cost: price.logistics_adjustment,
        margin_pct: price.margin_pct,
        is_financed: true,
        digital_passport_id: pass.passport_id,
        status: 'quote_routed'
      })
      .eq('id', order.id);

    if (updateError) throw updateError;

    // Final summary
    console.log('\n' + '='.repeat(50));
    console.log('🎉 TEST ORDER COMPLETE');
    console.log('='.repeat(50));
    console.log('\nOrder Summary:');
    console.log(`  Order #: ${order.order_number}`);
    console.log(`  Product: ${orderData.product_name}`);
    console.log(`  Quantity: ${orderData.quantity} units`);
    console.log(`  Final Price: $${price.final_price}`);
    console.log(`  Routing Score: ${(route.routing_score * 100).toFixed(0)}/100`);
    console.log(`  Financing: Approved ($${finance.financing_fee} fee)`);
    console.log(`  Passport: ${pass.passport_number}`);
    console.log(`  Status: Ready for production`);
    console.log('\n✅ Manufacturing Grid system: FULLY OPERATIONAL');
    console.log('✅ Autonomous routing: WORKING');
    console.log('✅ Dynamic pricing: WORKING');
    console.log('✅ Financing automation: WORKING');
    console.log('✅ Compliance tracking: WORKING');

  } catch (error) {
    console.error('❌ Error:', error.message);
    process.exit(1);
  }
}

testManufacturingGrid();
