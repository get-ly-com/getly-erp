#!/usr/bin/env node

/**
 * Seed Supply Chain Phase 4 Predictive Intelligence
 * Populates test data for risk signals, health metrics, price forecasts, and alerts
 */

import { createClient } from '@supabase/supabase-js';
import dotenv from 'dotenv';

dotenv.config({ path: '.env.local' });

const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL;
const supabaseKey = process.env.SUPABASE_SERVICE_ROLE_KEY;

if (!supabaseUrl || !supabaseKey) {
  console.error('Missing SUPABASE_URL or SUPABASE_SERVICE_ROLE_KEY');
  process.exit(1);
}

const supabase = createClient(supabaseUrl, supabaseKey);

async function seedSupplyChainPhase4() {
  try {
    console.log('🌱 Seeding Supply Chain Phase 4 test data...\n');

    // Get a test network and nodes
    const { data: networks, error: networkErr } = await supabase
      .from('supply_chain_networks')
      .select('id, tenant_id')
      .eq('status', 'active')
      .limit(1);

    if (networkErr || !networks || networks.length === 0) {
      console.error('❌ No active networks found. Please create one first.');
      return;
    }

    const networkId = networks[0].id;
    const tenantId = networks[0].tenant_id;

    console.log(`✓ Using network: ${networkId}`);
    console.log(`✓ Tenant: ${tenantId}\n`);

    // Get nodes
    const { data: nodes, error: nodesErr } = await supabase
      .from('supply_chain_nodes')
      .select('id')
      .eq('network_id', networkId)
      .limit(5);

    if (nodesErr || !nodes || nodes.length === 0) {
      console.error('❌ No nodes found in network. Please add suppliers first.');
      return;
    }

    console.log(`✓ Found ${nodes.length} nodes\n`);

    // 1. Seed supplier health metrics
    console.log('📊 Seeding supplier health metrics...');
    for (const node of nodes) {
      const metricsData = {
        network_id: networkId,
        node_id: node.id,
        metric_date: new Date().toISOString().split('T')[0],
        financial_health_score: Math.random() * 100,
        operational_health_score: Math.random() * 100,
        regulatory_compliance_score: Math.random() * 100,
        environmental_score: Math.random() * 100,
        debt_to_equity_ratio: Math.random() * 2,
        current_ratio: 1 + Math.random() * 2,
        revenue_growth_percent: (Math.random() - 0.5) * 20,
        profit_margin_percent: Math.random() * 15,
        on_time_delivery_percent: 70 + Math.random() * 30,
        defect_rate_percent: Math.random() * 5,
        bankruptcy_risk_score: Math.random() * 100,
        regulatory_risk_score: Math.random() * 100,
        environmental_risk_score: Math.random() * 100,
        overall_health_score: Math.random() * 100,
        health_trend: ['improving', 'stable', 'declining'][Math.floor(Math.random() * 3)],
        score_change_7d: (Math.random() - 0.5) * 10,
        score_change_30d: (Math.random() - 0.5) * 20,
        tenant_id: tenantId
      };

      const { error } = await supabase
        .from('supply_chain_supplier_health_metrics')
        .insert([metricsData]);

      if (error && !error.message.includes('duplicate')) {
        console.error(`Error seeding metrics for node ${node.id}:`, error);
      }
    }
    console.log(`✓ Seeded ${nodes.length} health metrics\n`);

    // 2. Seed market price forecasts
    console.log('💹 Seeding market price forecasts...');
    const products = ['Electronics', 'Raw Materials', 'Chemicals', 'Textiles', 'Metals'];
    for (const product of products) {
      const basePrice = 100 + Math.random() * 1000;
      const change30d = (Math.random() - 0.5) * 20;
      const change60d = (Math.random() - 0.5) * 30;
      const change90d = (Math.random() - 0.5) * 40;

      const forecastData = {
        network_id: networkId,
        product_category: product,
        currency_code: 'USD',
        forecast_date: new Date().toISOString().split('T')[0],
        forecast_start_date: new Date().toISOString().split('T')[0],
        forecast_end_date: new Date(Date.now() + 90 * 24 * 60 * 60 * 1000).toISOString().split('T')[0],
        current_price: basePrice,
        forecast_30d_price: basePrice * (1 + change30d / 100),
        forecast_60d_price: basePrice * (1 + change60d / 100),
        forecast_90d_price: basePrice * (1 + change90d / 100),
        predicted_change_30d: change30d,
        predicted_change_60d: change60d,
        predicted_change_90d: change90d,
        volatility_30d: Math.random() * 15,
        volatility_90d: Math.random() * 20,
        price_range_min: basePrice * 0.8,
        price_range_max: basePrice * 1.2,
        confidence_score: 0.6 + Math.random() * 0.4,
        confidence_level: ['low', 'medium', 'high'][Math.floor(Math.random() * 3)],
        demand_indicator: ['rising', 'stable', 'falling'][Math.floor(Math.random() * 3)],
        supply_indicator: ['rising', 'stable', 'falling'][Math.floor(Math.random() * 3)],
        external_factors: {
          tariff_impact: Math.random() * 10 - 5,
          weather_impact: Math.random() * 5,
          geopolitical_impact: Math.random() * 8
        },
        forecast_method: 'hybrid',
        data_points_used: 50 + Math.floor(Math.random() * 100),
        last_training_date: new Date().toISOString().split('T')[0],
        tenant_id: tenantId
      };

      const { error } = await supabase
        .from('supply_chain_market_price_forecasts')
        .insert([forecastData]);

      if (error && !error.message.includes('duplicate')) {
        console.error(`Error seeding forecast for ${product}:`, error);
      }
    }
    console.log(`✓ Seeded ${products.length} price forecasts\n`);

    // 3. Seed geopolitical risks
    console.log('🌍 Seeding geopolitical risks...');
    const countries = ['CN', 'IN', 'RU', 'KP', 'IR'];
    const riskCategories = ['political', 'security', 'trade', 'sanctions', 'conflict'];

    for (const country of countries) {
      for (const category of riskCategories) {
        if (Math.random() > 0.7) { // Only 30% chance per combination
          const geoRiskData = {
            country_code: country,
            country_name: `Country ${country}`,
            region: 'Test Region',
            current_risk_score: 30 + Math.random() * 70,
            risk_category: category,
            assessment_date: new Date().toISOString().split('T')[0],
            valid_until: new Date(Date.now() + 90 * 24 * 60 * 60 * 1000).toISOString().split('T')[0],
            risk_description: `${category} risk assessment for ${country}`,
            affected_industries: ['Manufacturing', 'Electronics', 'Textiles'],
            expected_impact: ['low', 'medium', 'high', 'critical'][Math.floor(Math.random() * 4)],
            tariff_changes: {
              estimated_increase_percent: Math.random() * 20
            },
            trade_restrictions: {},
            source: 'analyst',
            confidence_score: 0.6 + Math.random() * 0.4
          };

          const { error } = await supabase
            .from('supply_chain_geopolitical_risk_index')
            .insert([geoRiskData]);

          if (error && !error.message.includes('duplicate')) {
            console.error(`Error seeding geopolitical risk:`, error);
          }
        }
      }
    }
    console.log(`✓ Seeded geopolitical risks\n`);

    // 4. Seed port congestion data
    console.log('⛴️  Seeding port congestion data...');
    const ports = [
      { code: 'SGP', name: 'Port of Singapore' },
      { code: 'SHA', name: 'Port of Shanghai' },
      { code: 'HK', name: 'Port of Hong Kong' },
      { code: 'LA', name: 'Port of Los Angeles' },
      { code: 'RTM', name: 'Port of Rotterdam' }
    ];

    for (const port of ports) {
      const congestionData = {
        port_code: port.code,
        port_name: port.name,
        country_code: 'XX',
        congestion_date: new Date().toISOString().split('T')[0],
        congestion_percent: Math.random() * 100,
        congestion_level: ['low', 'moderate', 'high', 'severe'][Math.floor(Math.random() * 4)],
        avg_vessel_delay_days: Math.random() * 20,
        expected_wait_days: Math.random() * 15,
        total_containers_waiting: Math.floor(Math.random() * 10000),
        average_container_dwell_time_hours: 48 + Math.random() * 72,
        trend: ['improving', 'stable', 'worsening'][Math.floor(Math.random() * 3)]
      };

      const { error } = await supabase
        .from('supply_chain_port_congestion_index')
        .insert([congestionData]);

      if (error && !error.message.includes('duplicate')) {
        console.error(`Error seeding port congestion:`, error);
      }
    }
    console.log(`✓ Seeded ${ports.length} port congestion records\n`);

    // 5. Seed currency volatility data
    console.log('💱 Seeding currency volatility data...');
    const currencyPairs = ['USD/CNY', 'USD/EUR', 'USD/GBP', 'USD/JPY', 'USD/INR'];

    for (const pair of currencyPairs) {
      const baseRate = 1 + Math.random() * 7;
      const volatilityData = {
        currency_pair: pair,
        base_currency: pair.split('/')[0],
        quote_currency: pair.split('/')[1],
        record_date: new Date().toISOString().split('T')[0],
        current_rate: baseRate,
        previous_rate: baseRate * (1 + (Math.random() - 0.5) * 0.05),
        volatility_7d: Math.random() * 0.1,
        volatility_30d: Math.random() * 0.15,
        volatility_90d: Math.random() * 0.2,
        change_percent: (Math.random() - 0.5) * 10,
        trend: ['appreciating', 'stable', 'depreciating'][Math.floor(Math.random() * 3)]
      };

      const { error } = await supabase
        .from('supply_chain_currency_volatility_index')
        .insert([volatilityData]);

      if (error && !error.message.includes('duplicate')) {
        console.error(`Error seeding currency volatility:`, error);
      }
    }
    console.log(`✓ Seeded ${currencyPairs.length} currency volatility records\n`);

    // 6. Create risk signals (simulating detection)
    console.log('⚠️  Creating risk signals...');
    if (nodes.length > 0) {
      const nodeId = nodes[0].id;

      // Simulate a few different risk types
      const riskData = {
        network_id: networkId,
        node_id: nodeId,
        risk_type: 'supplier_bankruptcy',
        severity: 'high',
        detected_at: new Date().toISOString(),
        impact_start_date: new Date().toISOString().split('T')[0],
        probability_percent: 65,
        confidence_score: 0.75,
        status: 'active',
        mitigation_plan: 'Diversify suppliers, increase safety stock',
        source_data: {
          financial_health: 42,
          debt_to_equity: 1.8,
          trend: 'declining'
        },
        tenant_id: tenantId
      };

      const { error } = await supabase
        .from('supply_chain_risk_signals')
        .insert([riskData]);

      if (error && !error.message.includes('duplicate')) {
        console.error('Error creating risk signal:', error);
      }
    }
    console.log('✓ Created risk signals\n');

    // 7. Create alert rules
    console.log('📋 Creating alert rules...');
    const alertRules = [
      {
        network_id: networkId,
        rule_name: 'Bankruptcy Risk Alert',
        rule_type: 'bankruptcy_risk',
        trigger_condition: { metric: 'bankruptcy_risk_score', operator: '>', threshold: 70 },
        time_horizon_days: 30,
        alert_severity: 'critical',
        is_enabled: true,
        notify_on_trigger: true,
        notify_channels: { email: true, dashboard: true },
        min_confidence_percent: 60,
        tenant_id: tenantId
      },
      {
        network_id: networkId,
        rule_name: 'Price Spike Alert',
        rule_type: 'price_spike',
        trigger_condition: { metric: 'price_change', operator: '>', threshold: 15 },
        time_horizon_days: 30,
        alert_severity: 'high',
        is_enabled: true,
        notify_on_trigger: true,
        notify_channels: { email: true, dashboard: true },
        min_confidence_percent: 50,
        tenant_id: tenantId
      },
      {
        network_id: networkId,
        rule_name: 'Port Congestion Warning',
        rule_type: 'port_delay',
        trigger_condition: { metric: 'congestion_level', operator: '=', threshold: 'high' },
        time_horizon_days: 60,
        alert_severity: 'medium',
        is_enabled: true,
        notify_on_trigger: true,
        notify_channels: { email: true, dashboard: true },
        min_confidence_percent: 50,
        tenant_id: tenantId
      }
    ];

    for (const rule of alertRules) {
      const { error } = await supabase
        .from('supply_chain_alert_rules')
        .insert([rule]);

      if (error && !error.message.includes('duplicate')) {
        console.error('Error creating alert rule:', error);
      }
    }
    console.log(`✓ Created ${alertRules.length} alert rules\n`);

    // 8. Create sample alerts
    console.log('🔔 Creating sample alerts...');
    const alerts = [
      {
        network_id: networkId,
        alert_type: 'supplier_bankruptcy',
        time_horizon: '30d',
        severity: 'critical',
        trigger_metric: 'bankruptcy_risk_score',
        trigger_value: 72,
        trigger_threshold: 70,
        estimated_impact_value: 500000,
        status: 'new',
        alert_message: 'Critical: Supplier bankruptcy risk detected. Immediate action recommended.',
        recommendation: 'Review supplier financials and consider alternative suppliers',
        sent_at: new Date().toISOString(),
        tenant_id: tenantId
      },
      {
        network_id: networkId,
        alert_type: 'price_spike',
        time_horizon: '30d',
        severity: 'high',
        trigger_metric: 'price_change_percent',
        trigger_value: 18,
        trigger_threshold: 15,
        estimated_impact_value: 250000,
        status: 'new',
        alert_message: 'High: Price spike detected on key materials. Market volatility increasing.',
        recommendation: 'Consider forward buying or long-term contracts to hedge price risk',
        sent_at: new Date().toISOString(),
        tenant_id: tenantId
      },
      {
        network_id: networkId,
        alert_type: 'port_congestion',
        time_horizon: '60d',
        severity: 'medium',
        trigger_metric: 'port_congestion_level',
        trigger_value: 85,
        trigger_threshold: 70,
        estimated_impact_value: 100000,
        status: 'acknowledged',
        alert_message: 'Port congestion expected in 60 days. Plan shipments accordingly.',
        recommendation: 'Consider alternative ports or prepone shipments to avoid congestion',
        sent_at: new Date(Date.now() - 24 * 60 * 60 * 1000).toISOString(),
        tenant_id: tenantId
      }
    ];

    for (const alert of alerts) {
      const { error } = await supabase
        .from('supply_chain_alert_history')
        .insert([alert]);

      if (error && !error.message.includes('duplicate')) {
        console.error('Error creating alert:', error);
      }
    }
    console.log(`✓ Created ${alerts.length} sample alerts\n`);

    console.log('✅ Supply Chain Phase 4 seeding complete!\n');
    console.log('📊 Data overview:');
    console.log(`  - Supplier health metrics: ${nodes.length}`);
    console.log(`  - Price forecasts: ${products.length}`);
    console.log(`  - Geopolitical risks: Multiple`);
    console.log(`  - Port congestion records: ${ports.length}`);
    console.log(`  - Currency pairs: ${currencyPairs.length}`);
    console.log(`  - Alert rules: ${alertRules.length}`);
    console.log(`  - Sample alerts: ${alerts.length}`);
    console.log('\n🎯 Visit /dashboard/supply-chain/alerts to view the alert system');

  } catch (error) {
    console.error('❌ Error seeding data:', error);
    process.exit(1);
  }
}

seedSupplyChainPhase4();
