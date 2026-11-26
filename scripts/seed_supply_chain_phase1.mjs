#!/usr/bin/env node
/**
 * Seed data for Supply Chain OS Layer 1: Real-Time Supply Mesh
 * 1,000 suppliers + 100 test companies + 10,000 PO templates
 */

import { createClient } from '@supabase/supabase-js';

const supabase = createClient(process.env.SUPABASE_URL, process.env.SUPABASE_SERVICE_KEY);

const INDUSTRIES = [
  'Accounting', 'Pharmaceuticals', 'Luxury Goods', 'Electronics', 'Fashion',
  'Food & Beverage', 'Automotive', 'Chemicals', 'Machinery', 'Textiles'
];

const COUNTRIES = [
  'US', 'CN', 'DE', 'IN', 'JP', 'BR', 'MX', 'SG', 'AE', 'GB',
  'FR', 'IT', 'ES', 'NL', 'SE', 'CH', 'PL', 'TR', 'TH', 'VN'
];

async function generateSuppliers() {
  const suppliers = [];
  for (let i = 0; i < 1000; i++) {
    const country = COUNTRIES[Math.floor(Math.random() * COUNTRIES.length)];
    const capability = Math.random() > 0.5 ? 'manufacturing' : 'logistics';
    const minOrder = Math.floor(Math.random() * 1000) + 100;
    const leadTime = Math.floor(Math.random() * 90) + 7;

    suppliers.push({
      name: `Supplier ${String(i + 1).padStart(4, '0')} - ${country}`,
      location_country: country,
      capability_type: capability,
      min_order_quantity: minOrder,
      lead_time_days: leadTime,
      quality_score: (Math.random() * 40 + 60).toFixed(1),
      financial_health_score: (Math.random() * 50 + 50).toFixed(1),
      geopolitical_risk_score: (Math.random() * 30 + 20).toFixed(1),
      is_active: true,
      created_at: new Date().toISOString(),
    });
  }

  const { error } = await supabase.from('supply_mesh.suppliers').insert(suppliers);
  if (error) throw error;
  console.log(`✓ Created 1,000 suppliers`);
}

async function generateTestCompanies() {
  const companies = [];
  for (let i = 0; i < 100; i++) {
    const industry = INDUSTRIES[i % INDUSTRIES.length];
    const country = COUNTRIES[i % COUNTRIES.length];

    companies.push({
      company_name: `Test Company ${String(i + 1).padStart(3, '0')} - ${industry}`,
      industry,
      country_base: country,
      annual_revenue: Math.floor(Math.random() * 100000000) + 1000000,
      employee_count: Math.floor(Math.random() * 1000) + 10,
      credit_limit: Math.floor(Math.random() * 5000000) + 100000,
      is_test_company: true,
      created_at: new Date().toISOString(),
    });
  }

  const { error } = await supabase.from('supply_mesh.test_companies').insert(companies);
  if (error) throw error;
  console.log(`✓ Created 100 test companies`);
}

async function generatePOTemplates() {
  const templates = [];

  for (let i = 0; i < 10000; i++) {
    const qty = Math.floor(Math.random() * 50000) + 100;
    const unitPrice = Math.floor(Math.random() * 1000) + 1;

    templates.push({
      po_number: `PO-${String(i + 1).padStart(6, '0')}`,
      product_description: `Product ${Math.floor(i / 100)}`,
      quantity: qty,
      unit_price: unitPrice,
      currency: 'USD',
      delivery_days: Math.floor(Math.random() * 90) + 7,
      created_at: new Date().toISOString(),
    });
  }

  // Batch insert in chunks of 500
  for (let i = 0; i < templates.length; i += 500) {
    const batch = templates.slice(i, i + 500);
    const { error } = await supabase.from('supply_mesh.po_templates').insert(batch);
    if (error) throw error;
  }
  console.log(`✓ Created 10,000 PO templates`);
}

async function main() {
  try {
    console.log('Seeding Supply Chain OS Layer 1 (Mesh)...\n');
    await generateSuppliers();
    await generateTestCompanies();
    await generatePOTemplates();
    console.log('\n✓ Layer 1 seed complete');
  } catch (error) {
    console.error('Seed error:', error.message);
    process.exit(1);
  }
}

main();
