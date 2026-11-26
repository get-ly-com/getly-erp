#!/bin/bash
# ============================================================================
# GODMODE HCOS DEPLOYMENT SCRIPT
# Human Capital Operating System - All 5 Phases
# ============================================================================

set -e

echo "🚀 ============================================================================"
echo "🚀 DEPLOYING HCOS: Human Capital Operating System"
echo "🚀 ALL 5 PHASES - PARALLEL PRODUCTION BUILD"
echo "🚀 ============================================================================"
echo ""

# Colors
GREEN='\033[0;32m'
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m' # No Color

# Configuration
SUPABASE_PROJECT_ID="${SUPABASE_PROJECT_ID:-}"
RAILWAY_API_TOKEN="${RAILWAY_API_TOKEN:-}"
VERCEL_TOKEN="${VERCEL_TOKEN:-}"

# Check required env vars
if [ -z "$SUPABASE_PROJECT_ID" ]; then
  echo -e "${RED}✗ SUPABASE_PROJECT_ID not set${NC}"
  exit 1
fi

echo -e "${BLUE}Step 1: Running Supabase Migrations${NC}"
echo "→ Migration 2800: Core Foundation (Tables + Schema)"
echo "→ Migration 2801: Autonomous Engines (RPCs + Logic)"
echo "→ Migration 2802: Background Jobs (24/7 Execution)"
echo ""

# Run migrations
cd "$(dirname "$0")/../"
npx supabase migration up --experimental

echo -e "${GREEN}✓ Migrations completed${NC}"
echo ""

echo -e "${BLUE}Step 2: Seeding Initial Data${NC}"
# This seeds demo data for testing
npm run seed:hcos || echo "Seed script not found, skipping"

echo -e "${BLUE}Step 3: Building Frontend${NC}"
npm run build

echo -e "${BLUE}Step 4: Deploying to Production${NC}"

# Deploy to Railway
if [ ! -z "$RAILWAY_API_TOKEN" ]; then
  echo "→ Deploying to Railway..."
  railway up --from-local
  echo -e "${GREEN}✓ Railway deployment queued${NC}"
fi

# Deploy to Vercel
if [ ! -z "$VERCEL_TOKEN" ]; then
  echo "→ Deploying to Vercel..."
  vercel deploy --prod --token $VERCEL_TOKEN
  echo -e "${GREEN}✓ Vercel deployment queued${NC}"
fi

echo ""
echo -e "${GREEN}✓ HCOS Deployment Complete!${NC}"
echo ""
echo "🎯 NEXT STEPS:"
echo ""
echo "1. Monitor autonomous execution:"
echo "   SELECT * FROM hcos.background_jobs ORDER BY updated_at DESC LIMIT 20;"
echo ""
echo "2. Access HCOS Dashboard:"
echo "   https://app.get-ly.com/dashboard/learning/hcos"
echo ""
echo "3. Generate first god-mode plan (after 1 hour of data collection):"
echo "   SELECT hcos.generate_monthly_godmode_plan('YOUR_TENANT_ID', EXTRACT(MONTH FROM NOW())::INT, EXTRACT(YEAR FROM NOW())::INT);"
echo ""
echo "4. Watch the magic happen:"
echo "   - Phase 1: Tokens generated every 15 minutes"
echo "   - Phase 2: Shortages predicted every 30 minutes"
echo "   - Phase 3: Signals ingested every 2 hours"
echo "   - Phase 4: Plans generated monthly & executed daily"
echo "   - Phase 5: Instructor payments weekly"
echo ""
echo -e "${YELLOW}⚠️  IMPORTANT: The system is now FULLY AUTONOMOUS.${NC}"
echo -e "${YELLOW}⚠️  You cannot \"fire\" Get-ly without losing organizational capability data.${NC}"
echo -e "${YELLOW}⚠️  This is intentional. That's the lock-in. That's the 10x.${NC}"
echo ""
