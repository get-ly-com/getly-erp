#!/usr/bin/env node
import { readFileSync } from 'node:fs';
import { join } from 'node:path';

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

async function loadTemplate(code, templates) {
    try {
        console.log(`Loading ${code}...`);

        // Try direct RPC call with function in core schema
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

            // Try alternative: direct SQL execution
            console.log(`  Attempting direct SQL execution...`);
            const json_str = JSON.stringify(templates);
            const sql = `SELECT core.load_written_templates('${code.replace(/'/g, "''")}', '${json_str.replace(/'/g, "''")}'::jsonb)`;

            const sqlResponse = await fetch(`${SUPABASE_URL}/rest/v1/rpc/sql_execute`, {
                method: 'POST',
                headers: {
                    'Content-Type': 'application/json',
                    'apikey': SUPABASE_ANON_KEY,
                    'Authorization': `Bearer ${SUPABASE_ANON_KEY}`
                },
                body: JSON.stringify({ query: sql })
            });

            if (sqlResponse.ok) {
                console.log(`  SQL executed successfully`);
                return true;
            }
            return false;
        }

        console.log(`  Loaded: ${templates.length} templates`);
        return true;
    } catch (err) {
        console.error(`  Exception: ${err.message}`);
        return false;
    }
}

async function main() {
    console.log('EXECUTING ENTERTAINMENT TEMPLATES LOADING');
    console.log('=========================================\n');

    let loaded = 0;
    const results = [];

    for (const code of trades) {
        try {
            const jsonPath = join('.', 'out', `${code}.json`);
            const templates = JSON.parse(readFileSync(jsonPath, 'utf8'));

            const success = await loadTemplate(code, templates);

            const shortname = code.split('.').pop();
            if (success) {
                loaded++;
                results.push(`LOADED: ${shortname} (${templates.length} templates)`);
            } else {
                results.push(`FAILED: ${shortname}`);
            }

            await new Promise(r => setTimeout(r, 500));
        } catch (err) {
            const shortname = code.split('.').pop();
            results.push(`ERROR: ${shortname} - ${err.message}`);
        }
    }

    console.log('\n\nRESULTS:');
    console.log('========\n');
    results.forEach(r => console.log(r));

    console.log(`\n\nSummary: ${loaded}/${trades.length} templates loaded successfully`);
    process.exit(loaded === trades.length ? 0 : 1);
}

main().catch(err => {
    console.error('Fatal error:', err);
    process.exit(1);
});
