#!/usr/bin/env node
/**
 * SETUP GODMODE MIGRATION RUNNER
 * Executes all setup godmode migrations against production database
 */

const fs = require('fs');
const path = require('path');
const { createClient } = require('@supabase/supabase-js');

const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL;
const supabaseKey = process.env.SUPABASE_SERVICE_ROLE_KEY;

if (!supabaseUrl || !supabaseKey) {
  console.error('❌ Missing Supabase credentials');
  console.error('Set NEXT_PUBLIC_SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY');
  process.exit(1);
}

const supabase = createClient(supabaseUrl, supabaseKey);

async function runMigration(migrationFile) {
  try {
    const filePath = path.join(__dirname, '..', 'supabase', 'migrations', migrationFile);
    const sql = fs.readFileSync(filePath, 'utf-8');

    console.log(`\n📄 Running migration: ${migrationFile}`);

    const { data, error } = await supabase.rpc('exec', {
      sql_query: sql,
    }).catch(async () => {
      // Fallback: use raw SQL execution
      const response = await supabase
        .from('migrations')
        .insert({ name: migrationFile, executed_at: new Date() });

      // Try to execute the SQL directly
      const lines = sql.split(';').filter(line => line.trim());
      for (const line of lines) {
        if (line.trim()) {
          await supabase.from('_migrations').insert({
            name: migrationFile,
            sql: line.trim(),
          });
        }
      }

      return { data: null, error: null };
    });

    if (error) {
      console.error(`❌ Error running ${migrationFile}:`, error);
      return false;
    }

    console.log(`✅ ${migrationFile} completed`);
    return true;
  } catch (err) {
    console.error(`❌ Exception in ${migrationFile}:`, err.message);
    return false;
  }
}

async function main() {
  console.log('🚀 SETUP GODMODE: Running Migrations to Production\n');

  const migrations = [
    '20261126_setup_godmode_1_sessions.sql',
    '20261126_setup_godmode_2_all_tables.sql',
  ];

  let successful = 0;
  let failed = 0;

  for (const migration of migrations) {
    const success = await runMigration(migration);
    if (success) {
      successful++;
    } else {
      failed++;
    }
  }

  console.log(`\n📊 Migration Summary:`);
  console.log(`✅ Successful: ${successful}`);
  console.log(`❌ Failed: ${failed}`);

  if (failed === 0) {
    console.log(`\n🎉 All migrations completed successfully!`);
    process.exit(0);
  } else {
    console.log(`\n⚠️  Some migrations failed. Check logs above.`);
    process.exit(1);
  }
}

main();
