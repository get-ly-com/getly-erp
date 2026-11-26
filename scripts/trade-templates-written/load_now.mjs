#!/usr/bin/env node
/**
 * Direct template loader - Execute all 130 trades NOW
 * Uses Supabase PostgREST API with SQL execution
 */

import fs from 'fs/promises';
import path from 'path';
import { fileURLToPath } from 'url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));

const SUPABASE_URL = 'https://tgnlwebvbuppafytztym.supabase.co';
const SUPABASE_KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InRnbmx3ZWJ2YnVwcGFmeXR6dHltIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTM0NjI3NDMsImV4cCI6MjEwOTAzODc0M30.e-j7w6kNa6RfRPatYnGSDkwEhqDDV4xR1peu6dQ6Usg';

// Cache for loaded trades
const loadedTrades = [];
const failedTrades = [];

async function parseSQLFile() {
    const sqlFile = path.join(__dirname, 'load_all_trades.sql');
    const content = await fs.readFile(sqlFile, 'utf-8');

    const trades = [];
    const lines = content.split('\n');

    for (let i = 0; i < lines.length; i++) {
        const line = lines[i].trim();
        const commentMatch = line.match(/^-- ([^\s]+) \((\d+) templates\)$/);
        if (commentMatch) {
            const code = commentMatch[1];
            const count = parseInt(commentMatch[2]);

            let j = i + 1;
            while (j < lines.length && !lines[j].trim().startsWith('SELECT')) {
                j++;
            }

            if (j < lines.length) {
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

async function executeSQL(sql, retries = 3) {
    for (let attempt = 1; attempt <= retries; attempt++) {
        try {
            const response = await fetch(`${SUPABASE_URL}/rest/v1/rpc/sql_execute`, {
                method: 'POST',
                headers: {
                    'apikey': SUPABASE_KEY,
                    'Authorization': `Bearer ${SUPABASE_KEY}`,
                    'Content-Type': 'application/json',
                    'Prefer': 'return=representation'
                },
                body: JSON.stringify({ query: sql }),
                timeout: 90000
            });

            if (response.ok) {
                const data = await response.json();
                return { success: true, data };
            }

            if (response.status === 404 || response.status === 403) {
                // sql_execute endpoint might not be available, try alternative
                return { success: false, error: 'Endpoint not available', status: response.status };
            }

            if (attempt < retries) {
                await new Promise(r => setTimeout(r, 1000 * attempt));
                continue;
            }

            const error = await response.text();
            return { success: false, error, status: response.status };
        } catch (err) {
            if (attempt < retries) {
                await new Promise(r => setTimeout(r, 1000 * attempt));
                continue;
            }
            return { success: false, error: err.message };
        }
    }
}

async function main() {
    console.log('LOADING ALL TEMPLATES NOW');
    console.log('='.repeat(80));

    const trades = await parseSQLFile();
    console.log(`Found ${trades.length} trades to load\n`);

    let successCount = 0;
    let failCount = 0;

    for (let i = 0; i < trades.length; i++) {
        const trade = trades[i];
        const progress = `[${i + 1}/${trades.length}]`;

        process.stdout.write(`${progress} ${trade.code}... `);

        const result = await executeSQL(trade.sql);

        if (result.success) {
            console.log(`LOADED (${trade.count} templates)`);
            loadedTrades.push({ code: trade.code, count: trade.count });
            successCount++;
        } else {
            console.log(`FAILED: ${result.error || result.status}`);
            failedTrades.push({ code: trade.code, error: result.error });
            failCount++;
        }

        // Rate limiting
        await new Promise(r => setTimeout(r, 300));
    }

    console.log('\n' + '='.repeat(80));
    console.log('LOAD EXECUTION COMPLETE');
    console.log('='.repeat(80));

    const totalTemplates = loadedTrades.reduce((sum, t) => sum + t.count, 0);

    console.log(`\nResults:`);
    console.log(`  Loaded:   ${successCount}/${trades.length} trades`);
    console.log(`  Failed:   ${failCount}/${trades.length} trades`);
    console.log(`  Templates loaded: ${totalTemplates}`);

    if (failedTrades.length > 0 && failedTrades.length <= 10) {
        console.log(`\nFailed trades:`);
        failedTrades.forEach(t => console.log(`  - ${t.code}: ${t.error}`));
    } else if (failedTrades.length > 10) {
        console.log(`\n${failedTrades.length} trades failed`);
    }

    if (successCount > 0) {
        console.log(`\n✓ Successfully loaded ${successCount} trades with ${totalTemplates} templates`);
    }

    return successCount === trades.length ? 0 : 1;
}

main().then(code => process.exit(code)).catch(err => {
    console.error('Fatal error:', err);
    process.exit(1);
});
