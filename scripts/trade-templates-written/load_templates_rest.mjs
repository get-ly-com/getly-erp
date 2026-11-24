#!/usr/bin/env node
import { readFileSync } from 'node:fs';
import { join } from 'node:path';

const SUPABASE_URL = 'https://tgnlwebvbuppafytztym.supabase.co';
const SUPABASE_KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InRnbmx3ZWJ2YnVwcGFmeXR6dHltIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTM0NjI3NDMsImV4cCI6MjEwOTAzODc0M30.e-j7w6kNa6RfRPatYnGSDkwEhqDDV4xR1peu6dQ6Usg';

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
        // Build SQL query
        const sql = `SELECT core.load_written_templates('${code.replace(/'/g, "''")}', '${JSON.stringify(templates).replace(/'/g, "''")}'::jsonb)`;

        const response = await fetch(`${SUPABASE_URL}/rest/v1/rpc/sql`, {
            method: 'POST',
            headers: {
                'apikey': SUPABASE_KEY,
                'Authorization': `Bearer ${SUPABASE_KEY}`,
                'Content-Type': 'application/json'
            },
            body: JSON.stringify({
                query: sql
            })
        });

        const result = await response.json();

        if (!response.ok) {
            console.error(`ERROR ${code}: ${response.status} - ${result?.message || JSON.stringify(result)}`);
            return false;
        }

        console.log(`LOADED ${code}: ${templates.length} templates`);
        return true;
    } catch (err) {
        console.error(`EXCEPTION ${code}: ${err.message}`);
        return false;
    }
}

async function main() {
    console.log('Loading 9 entertainment trade templates...\n');

    let loaded = 0;
    for (const code of trades) {
        try {
            const jsonPath = join('.', 'out', `${code}.json`);
            const templates = JSON.parse(readFileSync(jsonPath, 'utf8'));

            const success = await loadTemplate(code, templates);
            if (success) loaded++;

            // Small delay between requests
            await new Promise(r => setTimeout(r, 500));
        } catch (err) {
            console.error(`EXCEPTION reading ${code}: ${err.message}`);
        }
    }

    console.log(`\n${loaded}/${trades.length} templates loaded successfully`);
    process.exit(loaded === trades.length ? 0 : 1);
}

main();
