#!/usr/bin/env node
/**
 * Direct template loader using Supabase JS client
 * Loads each template using core.load_written_templates() RPC
 */

import { createClient } from '@supabase/supabase-js';
import fs from 'fs/promises';
import path from 'path';
import { fileURLToPath } from 'url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));

const SUPABASE_URL = 'https://tgnlwebvbuppafytztym.supabase.co';
const SUPABASE_KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InRnbmx3ZWJ2YnVwcGFmeXR6dHltIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTM0NjI3NDMsImV4cCI6MjEwOTAzODc0M30.e-j7w6kNa6RfRPatYnGSDkwEhqDDV4xR1peu6dQ6Usg';

let supabase = null;

try {
  supabase = createClient(SUPABASE_URL, SUPABASE_KEY);
} catch (err) {
  console.error('Failed to initialize Supabase client:', err.message);
  process.exit(1);
}

async function getTrades() {
  const tradesDir = path.join(__dirname, 'out');
  const files = await fs.readdir(tradesDir);

  const trades = [];
  for (const file of files) {
    if (file.endsWith('.json')) {
      const code = file.replace('.json', '');
      const filePath = path.join(tradesDir, file);
      const content = await fs.readFile(filePath, 'utf-8');
      const data = JSON.parse(content);
      trades.push({ code, count: data.length, data });
    }
  }

  return trades.sort((a, b) => a.code.localeCompare(b.code));
}

async function loadTrade(code, templates) {
  try {
    console.log(`Loading ${code}...`);

    // Call the RPC function
    const { data, error } = await supabase.rpc('load_written_templates', {
      p_code: code,
      p_json: templates
    });

    if (error) {
      console.error(`  Error: ${error.message} (code: ${error.code})`);
      return { success: false, error: error.message };
    }

    console.log(`  OK: ${templates.length} templates loaded`);
    return { success: true, count: templates.length };
  } catch (err) {
    console.error(`  Exception: ${err.message}`);
    return { success: false, error: err.message };
  }
}

async function main() {
  console.log('TEMPLATE LOADER - Direct via Supabase JS Client');
  console.log('='.repeat(80));

  let trades = [];
  try {
    console.log('Loading trade files...');
    trades = await getTrades();
    console.log(`Found ${trades.length} trades\n`);
  } catch (err) {
    console.error('Failed to load trades:', err);
    process.exit(1);
  }

  if (trades.length === 0) {
    console.error('No trades found');
    process.exit(1);
  }

  console.log('LOADING TEMPLATES');
  console.log('='.repeat(80) + '\n');

  let loadedCount = 0;
  let failedCount = 0;
  const failedTrades = [];
  let totalTemplates = 0;

  for (let i = 0; i < trades.length; i++) {
    const trade = trades[i];
    process.stdout.write(`[${i + 1}/${trades.length}] `);

    const result = await loadTrade(trade.code, trade.data);

    if (result.success) {
      loadedCount++;
      totalTemplates += result.count;
    } else {
      failedCount++;
      failedTrades.push({ code: trade.code, error: result.error });
    }

    // Rate limiting
    await new Promise(r => setTimeout(r, 200));
  }

  console.log('\n' + '='.repeat(80));
  console.log('LOAD COMPLETE');
  console.log('='.repeat(80));

  console.log(`\nResults:`);
  console.log(`  Loaded:    ${loadedCount}/${trades.length} trades`);
  console.log(`  Failed:    ${failedCount}/${trades.length} trades`);
  console.log(`  Templates: ${totalTemplates} total`);

  if (failedTrades.length > 0) {
    console.log(`\nFailed trades:`);
    for (const trade of failedTrades.slice(0, 10)) {
      console.log(`  - ${trade.code}: ${trade.error}`);
    }
    if (failedTrades.length > 10) {
      console.log(`  ... and ${failedTrades.length - 10} more`);
    }
  }

  console.log(`\nSummary: ${loadedCount}/${trades.length} trades successfully loaded`);
  process.exit(failedCount === 0 ? 0 : 1);
}

main().catch(err => {
  console.error('Fatal error:', err);
  process.exit(1);
});
