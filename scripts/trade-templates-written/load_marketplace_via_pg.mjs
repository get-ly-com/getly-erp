#!/usr/bin/env node
/**
 * Load marketplace & gig economy templates into Supabase database
 * Runs: load_marketplace_templates.sql
 */

import { createClient } from '@supabase/supabase-js';
import * as fs from 'fs';
import * as path from 'path';
import { fileURLToPath } from 'url';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);

const SUPABASE_URL = process.env.SUPABASE_URL || 'https://oqtpbxlurnjadtxtryzr.supabase.co';
const SUPABASE_KEY = process.env.SUPABASE_SERVICE_ROLE_KEY;

if (!SUPABASE_KEY) {
  console.error('ERROR: SUPABASE_SERVICE_ROLE_KEY not set');
  process.exit(1);
}

const supabase = createClient(SUPABASE_URL, SUPABASE_KEY);

async function loadMarketplaceTemplates() {
  try {
    console.log('Loading marketplace templates from load_marketplace_templates.sql...\n');

    const sqlFile = path.join(__dirname, 'load_marketplace_templates.sql');
    const sql = fs.readFileSync(sqlFile, 'utf-8');

    // Split by semicolon and filter empty statements
    const statements = sql
      .split(';')
      .map(s => s.trim())
      .filter(s => s && !s.startsWith('--'));

    console.log(`Total SQL statements to execute: ${statements.length}\n`);

    let loaded = 0;
    let failed = 0;

    for (let i = 0; i < statements.length; i++) {
      const stmt = statements[i];

      // Extract trade code from comment if present
      const commentMatch = sql.substring(
        Math.max(0, sql.indexOf(stmt) - 200),
        sql.indexOf(stmt)
      ).match(/-- (marketplace_\d+\.[^(]+)/);

      const tradeCode = commentMatch ? commentMatch[1] : `batch_${i + 1}`;

      try {
        const { data, error } = await supabase.rpc('load_written_templates', {
          p_trade_code: extractTradeCode(stmt),
          p_templates_json: extractTemplatesJson(stmt)
        });

        if (error) {
          console.error(`✗ ${tradeCode}: ${error.message}`);
          failed++;
        } else {
          console.log(`✓ ${tradeCode}: loaded`);
          loaded++;
        }
      } catch (e) {
        console.error(`✗ ${tradeCode}: ${e.message}`);
        failed++;
      }
    }

    console.log(`\n${'='.repeat(60)}`);
    console.log(`Loaded: ${loaded}, Failed: ${failed}`);
    console.log(`Total templates: ${loaded * 9}`);

    return failed === 0;
  } catch (error) {
    console.error('ERROR:', error.message);
    return false;
  }
}

function extractTradeCode(stmt) {
  const match = stmt.match(/load_written_templates\('([^']+)'/);
  return match ? match[1] : 'unknown';
}

function extractTemplatesJson(stmt) {
  const match = stmt.match(/\$tpl\$(.*)\$tpl\$/s);
  return match ? match[1] : '[]';
}

async function main() {
  const success = await loadMarketplaceTemplates();
  process.exit(success ? 0 : 1);
}

main();
