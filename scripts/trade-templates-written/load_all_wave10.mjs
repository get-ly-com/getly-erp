#!/usr/bin/env node
import { readFileSync, readdirSync } from 'node:fs';
import { join } from 'node:path';
import { execSync } from 'node:child_process';

const SUPABASE_URL = 'https://tgnlwebvbuppafytztym.supabase.co';
const SUPABASE_ANON_KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InRnbmx3ZWJ2YnVwcGFmeXR6dHltIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTM0NjI3NDMsImV4cCI6MjEwOTAzODc0M30.e-j7w6kNa6RfRPatYnGSDkwEhqDDV4xR1peu6dQ6Usg';
const HERE = process.cwd();

async function sleep(ms) {
    return new Promise(r => setTimeout(r, ms));
}

async function loadTemplate(code, templates) {
    try {
        const response = await fetch(`${SUPABASE_URL}/rest/v1/rpc/load_written_templates`, {
            method: 'POST',
            headers: {
                'Content-Type': 'application/json',
                'apikey': SUPABASE_ANON_KEY,
                'Authorization': `Bearer ${SUPABASE_ANON_KEY}`,
                'Prefer': 'return=representation'
            },
            body: JSON.stringify({
                p_code: code,
                p_json: templates
            })
        });

        const data = await response.json();

        if (!response.ok) {
            console.error(`  Error (${response.status}):`, data?.message || JSON.stringify(data));
            return { success: false, rowCount: 0 };
        }

        // Extract row count from response
        const rowCount = Array.isArray(data) && data.length > 0 ? data[0].row_count || templates.length : templates.length;
        return { success: true, rowCount };
    } catch (err) {
        console.error(`  Exception: ${err.message}`);
        return { success: false, rowCount: 0 };
    }
}

function extractTradeCode(filename) {
    // Remove .json extension
    return filename.replace('.json', '');
}

async function verifyWithCheck(code) {
    try {
        const output = execSync(`python check.py ${code}`, { cwd: HERE, encoding: 'utf-8' });
        return output.includes('OK');
    } catch (err) {
        return false;
    }
}

async function main() {
    console.log('LOADING WAVE 10 BATCH 2 TEMPLATES (Construction & Available Trades)');
    console.log('====================================================================\n');

    // Get all JSON files from out/
    const outDir = join(HERE, 'out');
    const files = readdirSync(outDir).filter(f => f.endsWith('.json')).sort();

    console.log(`Found ${files.length} JSON files to load:\n`);

    const results = [];
    let loaded = 0;
    let verified = 0;
    let totalRows = 0;

    for (const filename of files) {
        const code = extractTradeCode(filename);
        const jsonPath = join(outDir, filename);

        try {
            console.log(`Loading ${code}...`);
            const templates = JSON.parse(readFileSync(jsonPath, 'utf8'));

            const loadResult = await loadTemplate(code, templates);

            if (loadResult.success) {
                console.log(`  ✓ Loaded: ${loadResult.rowCount} templates`);

                // Verify with check.py
                console.log(`  Verifying with check.py...`);
                const verified_ok = await verifyWithCheck(code);

                if (verified_ok) {
                    console.log(`  ✓ Verified: OK`);
                    loaded++;
                    verified++;
                    totalRows += loadResult.rowCount;
                    results.push({
                        code,
                        status: 'LOADED & VERIFIED',
                        rowCount: loadResult.rowCount
                    });
                } else {
                    console.log(`  ✗ Verification failed`);
                    results.push({
                        code,
                        status: 'LOADED (verify failed)',
                        rowCount: loadResult.rowCount
                    });
                    loaded++;
                    totalRows += loadResult.rowCount;
                }
            } else {
                console.log(`  ✗ Failed to load`);
                results.push({
                    code,
                    status: 'FAILED',
                    rowCount: 0
                });
            }

            // Rate limiting
            await sleep(300);
        } catch (err) {
            console.log(`  ✗ Error: ${err.message}`);
            results.push({
                code,
                status: 'ERROR',
                rowCount: 0
            });
        }
        console.log('');
    }

    console.log('\n\n====================================================================');
    console.log('FINAL RESULTS BY CATEGORY');
    console.log('====================================================================\n');

    // Group by prefix
    const byPrefix = {};
    results.forEach(r => {
        const prefix = r.code.split('_')[0];
        if (!byPrefix[prefix]) byPrefix[prefix] = [];
        byPrefix[prefix].push(r);
    });

    for (const [prefix, trades] of Object.entries(byPrefix).sort()) {
        const categoryName = {
            'banking': 'BANKING',
            'construction': 'CONSTRUCTION',
            'education': 'EDUCATION'
        }[prefix] || prefix.toUpperCase();

        console.log(`${categoryName} (${trades.length} trades):`);

        let prefixRows = 0;
        trades.forEach(r => {
            console.log(`  - ${r.code.split('.').pop()}: ${r.status} (${r.rowCount} rows)`);
            if (r.status.includes('LOADED')) {
                prefixRows += r.rowCount;
            }
        });
        console.log(`  Category Total: ${prefixRows} rows\n`);
    }

    console.log('====================================================================');
    console.log(`SUMMARY:                              `);
    console.log(`  Total files: ${files.length}`);
    console.log(`  Successfully loaded: ${loaded}/${files.length}`);
    console.log(`  Verified with check.py: ${verified}/${files.length}`);
    console.log(`  Total rows loaded: ${totalRows}`);
    console.log('====================================================================');

    console.log('\nNOTE: Automotive trades NOT FOUND in out/ directory');
    console.log('      (construction_5.*, banking_11.*, and education_14.* only)');

    process.exit(loaded === files.length ? 0 : 1);
}

main().catch(err => {
    console.error('Fatal error:', err);
    process.exit(1);
});
