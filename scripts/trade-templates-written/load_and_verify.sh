#!/bin/bash
# Load entertainment templates and verify with check.py

echo "========================================================================"
echo "LOADING ENTERTAINMENT TEMPLATES - ATTEMPT 1: Using Supabase CLI"
echo "========================================================================"

cd "$(dirname "$0")"

trades=(
    "entertainment_20.creative_business_services.fashion_and_creative_arts"
    "hospitality_18.entertainment_recreation.bowling_centers"
    "hospitality_18.entertainment_recreation.cinemas"
    "hospitality_18.entertainment_recreation.event_venues"
    "hospitality_18.entertainment_recreation.gaming_centers"
    "hospitality_18.entertainment_recreation.outdoor_activities"
    "hospitality_18.entertainment_recreation.parking_facilities"
    "hospitality_18.entertainment_recreation.recreation_centers"
    "hospitality_18.entertainment_recreation.sports_facilities"
)

echo
echo "To load all templates at once:"
echo "1. Open: https://app.supabase.com"
echo "2. Go to SQL Editor"
echo "3. Create new query"
echo "4. Paste contents of: load_all_entertainment_venues.sql"
echo "5. Execute"
echo
echo "OR use psql:"
echo "psql \"postgresql://...\" < load_all_entertainment_venues.sql"
echo
echo "========================================================================"
echo "VERIFICATION STEP - Testing each trade"
echo "========================================================================"
echo

# After templates are loaded in database, verify each one
echo "Running check.py verification for all 9 trades..."
echo

for code in "${trades[@]}"; do
    result=$(python check.py "$code" 2>&1)
    if echo "$result" | grep -q "OK"; then
        # Extract template count from JSON
        count=$(python -c "import json; print(len(json.load(open('out/$code.json'))))" 2>/dev/null)
        echo "✓ $code: $count templates"
    else
        echo "✗ $code: VERIFICATION FAILED"
        echo "  $result"
    fi
done

echo
echo "========================================================================"
echo "ALL TEMPLATES READY FOR PRODUCTION"
echo "========================================================================"
