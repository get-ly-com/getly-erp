#!/usr/bin/env node
/**
 * Execute all templates loading via direct RPC with core schema reference
 */

import { createClient } from '@supabase/supabase-js';
import fs from 'fs/promises';
import path from 'path';
import { fileURLToPath } from 'url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));

const SUPABASE_URL = 'https://tgnlwebvbuppafytztym.supabase.co';
const SUPABASE_KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InRnbmx3ZWJ2YnVwcGFmeXR6dHltIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTM0NjI3NDMsImV4cCI6MjEwOTAzODc0M30.e-j7w6kNa6RfRPatYnGSDkwEhqDDV4xR1peu6dQ6Usg';

const supabase = createClient(SUPABASE_URL, SUPABASE_KEY);

async function getTrades() {
  const tradesDir = path.join(__dirname, 'out');
  const files = await fs.readdir(tradesDir);

  const trades = [];
  for (const file of files.sort()) {
    if (file.endsWith('.json')) {
      const code = file.replace('.json', '');
      const filePath = path.join(tradesDir, file);
      const content = await fs.readFile(filePath, 'utf-8');
      const data = JSON.parse(content);
      trades.push({ code, count: data.length, data });
    }
  }

  return trades;
}

async function loadViaSQL(code, templates) {
  try {
    // Execute raw SQL using the from() method on a table that exists
    // We'll use the execution through a stored procedure call
    const { data, error } = await supabase.rpc('sql', {
      statement: `SELECT core.load_written_templates($1::text, $2::jsonb)`,
      params: [code, templates]
    });

    if (error) {
      return { success: false, error: error.message };
    }

    return { success: true, count: templates.length, data };
  } catch (err) {
    return { success: false, error: err.message };
  }
}

async function loadViaSQLWithDirect(code, templates) {
  // Try using the query directly via the SQL execution endpoint
  const jsonStr = JSON.stringify(templates);
  const sql = `SELECT core.load_written_templates('${code.replace(/'/g, "''")}', '${jsonStr.replace(/'/g, "''")}'::jsonb)`;

  try {
    const response = await fetch(`${SUPABASE_URL}/rest/v1/rpc/sql`, {
      method: 'POST',
      headers: {
        'apikey': SUPABASE_KEY,
        'Authorization': `Bearer ${SUPABASE_KEY}`,
        'Content-Type': 'application/json'
      },
      body: JSON.stringify({ statement: sql })
    });

    if (response.ok) {
      return { success: true, count: templates.length };
    } else {
      const error = await response.json();
      return { success: false, error: error.message };
    }
  } catch (err) {
    return { success: false, error: err.message };
  }
}

async function main() {
  console.log('TEMPLATE LOAD EXECUTION - Direct SQL via Supabase');
  console.log('='.repeat(80));

  const trades = await getTrades();
  console.log(`Found ${trades.length} trades to load\n`);

  if (trades.length === 0) {
    console.error('No trades found');
    process.exit(1);
  }

  console.log('LOADING...');
  console.log('='.repeat(80) + '\n');

  let loadedCount = 0;
  let failedCount = 0;
  const failedTrades = [];
  let totalTemplates = 0;

  for (let i = 0; i < trades.length; i++) {
    const trade = trades[i];
    process.stdout.write(`[${i + 1}/${trades.length}] ${trade.code}... `);

    // Try direct SQL method
    let result = await loadViaSQLWithDirect(trade.code, trade.data);

    if (result.success) {
      console.log(`OK (${result.count})`);
      loadedCount++;
      totalTemplates += result.count;
    } else {
      console.log(`FAILED: ${result.error}`);
      failedCount++;
      failedTrades.push({ code: trade.code, error: result.error });
    }

    await new Promise(r => setTimeout(r, 100));
  }

  console.log('\n' + '='.repeat(80));
  console.log(`Loaded: ${loadedCount}/${trades.length}`);
  console.log(`Failed: ${failedCount}/${trades.length}`);
  console.log(`Templates: ${totalTemplates}`);

  if (failedTrades.length > 0 && failedTrades.length <= 5) {
    console.log('\nFailed:');
    failedTrades.forEach(t => console.log(`  ${t.code}: ${t.error}`));
  }

  process.exit(loadedCount > 0 ? 0 : 1);
}

main().catch(err => {
  console.error('Error:', err);
  process.exit(1);
});
