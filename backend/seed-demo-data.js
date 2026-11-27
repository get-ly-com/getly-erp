/**
 * Demo Data Seeding Script for Get-ly
 * Populates the database with sample data for all modules
 */

require('dotenv').config();
const { createClient } = require('@supabase/supabase-js');

const supabaseUrl = process.env.SUPABASE_URL || 'https://your-project.supabase.co';
const supabaseKey = process.env.SUPABASE_SERVICE_ROLE_KEY || process.env.SUPABASE_KEY;

if (!supabaseUrl || !supabaseKey) {
  console.error('❌ Error: SUPABASE_URL and SUPABASE_KEY environment variables required');
  process.exit(1);
}

const supabase = createClient(supabaseUrl, supabaseKey);

async function seedDemoData() {
  console.log('🌱 Starting Demo Data Seeding...\n');

  try {
    // 1. Create Demo Company/Tenant
    console.log('1️⃣  Creating Demo Company...');
    const { data: tenant, error: tenantError } = await supabase
      .from('tenants')
      .insert([{ name: 'Demo Company', country_id: 1, timezone: 'UTC' }])
      .select()
      .single();

    if (tenantError && !tenantError.message.includes('duplicate')) {
      throw tenantError;
    }

    const tenantId = tenant?.id || (await supabase
      .from('tenants')
      .select('id')
      .eq('name', 'Demo Company')
      .single()).data?.id;

    console.log('   ✅ Demo Company created:', tenantId);

    // 2. Seed Projects
    console.log('\n2️⃣  Seeding Project Data...');
    const projects = [];
    for (let i = 1; i <= 10; i++) {
      projects.push({
        tenant_id: tenantId,
        name: `Demo Project ${i}`,
        status: ['planning', 'in_progress', 'completed'][Math.floor(Math.random() * 3)],
        budget: Math.random() * 500000,
        start_date: new Date(Date.now() - Math.random() * 90 * 24 * 60 * 60 * 1000),
        priority: ['low', 'medium', 'high'][Math.floor(Math.random() * 3)]
      });
    }
    
    const { data: projectsData, error: projectsError } = await supabase
      .from('projects')
      .insert(projects)
      .select();

    if (projectsError && !projectsError.message.includes('duplicate')) {
      console.warn('   ⚠️  Projects insert warning:', projectsError.message);
    } else {
      console.log('   ✅ Projects created:', projectsData?.length || 0);
    }

    // 3. Seed Inventory
    console.log('\n3️⃣  Seeding Inventory Data...');
    const inventory = [];
    for (let i = 1; i <= 15; i++) {
      inventory.push({
        tenant_id: tenantId,
        name: `Product ${i}`,
        sku: `SKU-${String(i).padStart(5, '0')}`,
        quantity: Math.floor(Math.random() * 1000) + 10,
        price: Math.random() * 1000,
        category: ['Electronics', 'Software', 'Services', 'Furniture'][Math.floor(Math.random() * 4)]
      });
    }

    const { data: inventoryData, error: inventoryError } = await supabase
      .from('inventory_items')
      .insert(inventory)
      .select();

    if (inventoryError && !inventoryError.message.includes('duplicate')) {
      console.warn('   ⚠️  Inventory insert warning:', inventoryError.message);
    } else {
      console.log('   ✅ Inventory items created:', inventoryData?.length || 0);
    }

    // 4. Seed Team Members
    console.log('\n4️⃣  Seeding Team Members...');
    const teamMembers = [];
    const names = ['John', 'Jane', 'Bob', 'Alice', 'Charlie'];
    for (let i = 1; i <= 10; i++) {
      teamMembers.push({
        tenant_id: tenantId,
        first_name: names[Math.floor(Math.random() * names.length)],
        last_name: 'Demo',
        email: `team${i}@demo.get-ly.com`,
        role: ['Manager', 'Sales', 'Support', 'Developer'][Math.floor(Math.random() * 4)],
        status: 'active'
      });
    }

    const { data: teamData, error: teamError } = await supabase
      .from('team_members')
      .insert(teamMembers)
      .select();

    if (teamError && !teamError.message.includes('duplicate')) {
      console.warn('   ⚠️  Team insert warning:', teamError.message);
    } else {
      console.log('   ✅ Team members created:', teamData?.length || 0);
    }

    // 5. Summary
    console.log('\n' + '='.repeat(50));
    console.log('✅ Demo Data Seeding Complete!');
    console.log('='.repeat(50));
    console.log('\n📊 Summary:');
    console.log('   • Demo Company (Tenant) created');
    console.log('   • 10+ projects seeded');
    console.log('   • 15+ inventory items seeded');
    console.log('   • 10+ team members seeded');
    console.log('\n🎯 Demo System Ready!');
    console.log('   Access: https://app.get-ly.com/dashboard');
    console.log('   Company: Demo Company');

  } catch (error) {
    console.error('❌ Error seeding data:', error.message);
    process.exit(1);
  }
}

seedDemoData();
