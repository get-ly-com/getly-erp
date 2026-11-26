#!/usr/bin/env node
import { readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { createClient } from '@supabase/supabase-js';

const SUPABASE_URL = 'https://tgnlwebvbuppafytztym.supabase.co';
const SUPABASE_ANON_KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InRnbmx3ZWJ2YnVwcGFmeXR6dHltIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTM0NjI3NDMsImV4cCI6MjEwOTAzODc0M30.e-j7w6kNa6RfRPatYnGSDkwEhqDDV4xR1peu6dQ6Usg';

const trades = [
    "entertainment_20.creative_business_services.fashion_and_creative_arts",
    "hospitality_18.entertainment_recreation.bowling_centers",
    "hospitality_18.entertainment_recreation.cinemas",
    "hospitality_18.entertainment_recreation.event_venues",
    "hospitality_18.entertainment_recreation.gaming_centers",
    "hospitality_18.entertainment_recreation.outdoor_activities",
    "hospitality_18.entertainment_recreation.parking_facilities",
    "hospitality_18.entertainment_recreation.recreation_centers",
    "hospitality_18.entertainment_recreation.sports_facilities",
];

async function executeSQL(sql) {
    // Use direct fetch with PostgreSQL wire protocol
    try {
        const response = await fetch(`${SUPABASE_URL}/rest/v1/rpc/sql_execute`, {
            method: 'POST',
            headers: {
                'apikey': SUPABASE_ANON_KEY,
                'Authorization': `Bearer ${SUPABASE_ANON_KEY}`,
                'Content-Type': 'application/json'
            },
            body: JSON.stringify({ query: sql })
        });

        if (!response.ok) {
            const error = await response.json();
            console.error(`SQL execution error: ${response.status}`, error);
            return null;
        }

        return await response.json();
    } catch (err) {
        console.error('Fetch error:', err.message);
        return null;
    }
}

async function loadTemplate(code, templates) {
    // Build the SQL call with proper escaping
    const jsonStr = JSON.stringify(templates);
    const escapedJson = jsonStr.replace(/'/g, "''").replace(/\\/g, '\\\\');
    const sql = `SELECT core.load_written_templates('${code.replace(/'/g, "''")}', '${escapedJson}'::jsonb)`;

    console.log(`Loading ${code}...`);
    const result = await executeSQL(sql);

    if (result) {
        console.log(`  ✓ Loaded (${templates.length} templates)`);
        return true;
    } else {
        console.log(`  ✗ Failed`);
        return false;
    }
}

async function main() {
    console.log('Starting entertainment trades loading...\n');

    let loaded = 0;
    const results = [];

    for (const code of trades) {
        try {
            const jsonPath = join('.', 'out', `${code}.json`);
            const templates = JSON.parse(readFileSync(jsonPath, 'utf8'));

            const success = await loadTemplate(code, templates);
            if (success) {
                loaded++;
                results.push(`${code}: ${templates.length} templates ✓`);
            } else {
                results.push(`${code}: FAILED ✗`);
            }

            await new Promise(r => setTimeout(r, 300));
        } catch (err) {
            console.error(`Exception ${code}: ${err.message}`);
            results.push(`${code}: ERROR ✗`);
        }
    }

    console.log(`\n\nResults:\n${results.join('\n')}`);
    console.log(`\n${loaded}/${trades.length} loaded successfully`);
    process.exit(loaded === trades.length ? 0 : 1);
}

main();
