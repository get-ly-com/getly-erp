#!/usr/bin/env node
/**
 * Load templates via the backend API endpoint
 * This calls POST /api/load-templates on the running server
 */

const API_BASE = process.env.API_BASE || 'https://api.get-ly.com';
const BATCH_SIZE = 10; // Load in batches to avoid timeouts

async function loadBatch(startIndex, limit) {
  try {
    console.log(`\nLoading batch starting at ${startIndex} (${limit} trades)...`);

    const response = await fetch(`${API_BASE}/api/load-templates`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ startIndex, limit })
    });

    if (!response.ok) {
      const error = await response.text();
      return { success: false, error, status: response.status };
    }

    return await response.json();
  } catch (err) {
    return { success: false, error: err.message };
  }
}

async function main() {
  console.log('TEMPLATE LOADER - Via Backend API');
  console.log('='.repeat(80));
  console.log(`API Base: ${API_BASE}`);

  // First, try a small batch to verify the API is working
  console.log('\nVerifying API connectivity...');
  const testResult = await loadBatch(0, 1);

  if (!testResult.success && testResult.error) {
    console.error(`API Error: ${testResult.error}`);
    console.error(`Status: ${testResult.status}`);

    if (testResult.status === 404 || testResult.error.includes('fetch')) {
      console.error(`\nAPI endpoint not available at ${API_BASE}`);
      console.error('Make sure the backend server is running:');
      console.error('  cd /path/to/multi-saas-production/frontend');
      console.error('  npm run dev');
      process.exit(1);
    }
  }

  if (!testResult.results || testResult.results.length === 0) {
    console.error('No results from API - check server logs');
    process.exit(1);
  }

  console.log('API is responding - proceeding with full load...\n');

  // Load all trades (130 total)
  const TOTAL_TRADES = 130;
  let totalLoaded = 0;
  let totalFailed = 0;
  const failedTrades = [];

  for (let startIdx = 0; startIdx < TOTAL_TRADES; startIdx += BATCH_SIZE) {
    const batchLimit = Math.min(BATCH_SIZE, TOTAL_TRADES - startIdx);
    const result = await loadBatch(startIdx, batchLimit);

    if (result.success === false) {
      console.error(`Batch failed: ${result.error}`);
      totalFailed += batchLimit;
      continue;
    }

    if (result.results) {
      result.results.forEach(r => {
        if (r.success) {
          console.log(`  [OK] ${r.code}: ${r.count} templates`);
          totalLoaded += r.count;
        } else {
          console.log(`  [FAIL] ${r.code}: ${r.error}`);
          failedTrades.push(r.code);
        }
      });
    }

    // Rate limiting between batches
    if (startIdx + BATCH_SIZE < TOTAL_TRADES) {
      await new Promise(r => setTimeout(r, 1000));
    }
  }

  console.log('\n' + '='.repeat(80));
  console.log('LOAD COMPLETE');
  console.log('='.repeat(80));

  console.log(`\nTotal templates loaded: ${totalLoaded}`);
  console.log(`Total failed: ${totalFailed}`);

  if (failedTrades.length > 0) {
    console.log(`\nFailed trades:`);
    failedTrades.slice(0, 20).forEach(t => console.log(`  - ${t}`));
    if (failedTrades.length > 20) {
      console.log(`  ... and ${failedTrades.length - 20} more`);
    }
  }

  process.exit(failedTrades.length === 0 ? 0 : 1);
}

main();
