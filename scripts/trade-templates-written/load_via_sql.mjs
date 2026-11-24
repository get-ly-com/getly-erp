#!/usr/bin/env node
/**
 * Load all written templates via Supabase SQL endpoint
 * Usage: node load_via_sql.mjs [--count-only]
 */

import fs from 'fs/promises';
import path from 'path';
import { fileURLToPath } from 'url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));

// Supabase configuration
const SUPABASE_URL = 'https://tgnlwebvbuppafytztym.supabase.co';
const SUPABASE_ANON_KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InRnbmx3ZWJ2YnVwcGFmeXR6dHltIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTM0NjI3NDMsImV4cCI6MjEwOTAzODc0M30.e-j7w6kNa6RfRPatYnGSDkwEhqDDV4xR1peu6dQ6Usg';

async function readAndParseSQLFile() {
    const sqlFile = path.join(__dirname, 'load_all_trades.sql');
    const content = await fs.readFile(sqlFile, 'utf-8');

    const trades = [];
    const lines = content.split('\n');

    for (let i = 0; i < lines.length; i++) {
        const line = lines[i].trim();

        // Look for comment lines with trade info
        const commentMatch = line.match(/^-- ([^\s]+) \((\d+) templates\)$/);
        if (commentMatch) {
            const code = commentMatch[1];
            const count = parseInt(commentMatch[2]);

            // Find the SELECT statement on the next line
            let j = i + 1;
            while (j < lines.length && !lines[j].trim().startsWith('SELECT')) {
                j++;
            }

            if (j < lines.length) {
                // Collect all lines until semicolon
                let sqlLines = [];
                while (j < lines.length) {
                    sqlLines.push(lines[j]);
                    if (lines[j].includes(';')) break;
                    j++;
                }

                const sql = sqlLines.join('\n').trim();
                if (sql) {
                    trades.push({ code, count, sql });
                }
            }
        }
    }

    return trades;
}

async function executeSQL(sql) {
    try {
        const response = await fetch(`${SUPABASE_URL}/rest/v1/rpc/sql_execute`, {
            method: 'POST',
            headers: {
                'apikey': SUPABASE_ANON_KEY,
                'Authorization': `Bearer ${SUPABASE_ANON_KEY}`,
                'Content-Type': 'application/json'
            },
            body: JSON.stringify({ query: sql }),
            timeout: 60000
        });

        return response.ok;
    } catch (err) {
        console.error(`SQL execution error: ${err.message}`);
        return false;
    }
}

async function main() {
    const countOnly = process.argv.includes('--count-only');

    console.log('Reading and parsing SQL file...');
    const trades = await readAndParseSQLFile();
    console.log(`Found ${trades.length} trades to load\n`);

    if (countOnly) {
        const totalTemplates = trades.reduce((sum, t) => sum + t.count, 0);
        console.log(`Total templates: ${totalTemplates}`);
        console.log(`Total trades: ${trades.length}`);
        return;
    }

    console.log('LOADING TEMPLATES');
    console.log('='.repeat(80));

    let loaded = 0;
    let failed = 0;
    const failedTrades = [];

    for (const trade of trades) {
        process.stdout.write(`${trade.code}... `);

        // Execute with timeout and retry
        let success = false;
        for (let attempt = 1; attempt <= 3; attempt++) {
            try {
                success = await executeSQL(trade.sql);
                if (success) break;
            } catch (err) {
                // Retry
            }
            if (attempt < 3) {
                await new Promise(r => setTimeout(r, 1000));
            }
        }

        if (success) {
            console.log(`OK (${trade.count} templates)`);
            loaded++;
        } else {
            console.log(`FAILED`);
            failed++;
            failedTrades.push(trade.code);
        }

        // Rate limiting
        await new Promise(r => setTimeout(r, 200));
    }

    console.log('\n' + '='.repeat(80));
    console.log('SUMMARY');
    console.log('='.repeat(80));
    console.log(`Loaded:  ${loaded}/${trades.length}`);
    console.log(`Failed:  ${failed}/${trades.length}`);

    if (failedTrades.length > 0) {
        console.log(`\nFailed trades:`);
        failedTrades.forEach(code => console.log(`  - ${code}`));
    }

    const totalTemplates = trades.reduce((sum, t) => sum + t.count, 0);
    console.log(`\nTotal templates to load: ${totalTemplates}`);
    if (loaded > 0) {
        const avgPerTrade = Math.round(totalTemplates / trades.length);
        console.log(`Loaded templates (estimated): ${loaded * avgPerTrade}`);
    }
}

main().catch(err => {
    console.error('Error:', err);
    process.exit(1);
});
