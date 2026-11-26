const { createClient } = require('@supabase/supabase-js')
const fs = require('fs')
const path = require('path')

const SUPABASE_URL = process.env.SUPABASE_URL
const SUPABASE_KEY = process.env.SUPABASE_SERVICE_ROLE_KEY

if (!SUPABASE_URL || !SUPABASE_KEY) {
    console.error('Error: Missing SUPABASE_URL or SUPABASE_SERVICE_ROLE_KEY environment variables')
    process.exit(1)
}

const supabase = createClient(SUPABASE_URL, SUPABASE_KEY)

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
]

async function loadTemplates() {
    console.log('Loading templates...')
    
    for (const code of trades) {
        try {
            const jsonPath = path.join(__dirname, 'out', `${code}.json`)
            const templates = JSON.parse(fs.readFileSync(jsonPath, 'utf8'))
            
            // Call the RPC function
            const { data, error } = await supabase.rpc('load_written_templates', {
                p_code: code,
                p_json: templates
            })
            
            if (error) {
                console.error(`ERROR loading ${code}:`, error.message)
            } else {
                console.log(`LOADED: ${code} (${templates.length} templates)`)
            }
        } catch (err) {
            console.error(`EXCEPTION loading ${code}:`, err.message)
        }
    }
}

loadTemplates()
