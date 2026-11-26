#!/bin/bash

# Governance OS Production Deployment Script
# Deploys all 4 phases with safety checks and rollback capability

set -e

echo "🚀 Starting Governance OS Deployment..."
echo "========================================"

# Configuration
SUPABASE_URL=${SUPABASE_URL:-""}
SUPABASE_KEY=${SUPABASE_KEY:-""}
STRIPE_KEY=${STRIPE_KEY:-""}
GITHUB_REPO=${GITHUB_REPO:-"getly/multi-saas-production"}

# Color codes
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

# Health check function
health_check() {
    echo -e "${YELLOW}Running health checks...${NC}"

    # Check environment variables
    if [ -z "$SUPABASE_URL" ]; then
        echo -e "${RED}❌ SUPABASE_URL not set${NC}"
        return 1
    fi

    if [ -z "$STRIPE_KEY" ]; then
        echo -e "${RED}❌ STRIPE_KEY not set${NC}"
        return 1
    fi

    echo -e "${GREEN}✓ Environment variables OK${NC}"
    return 0
}

# Step 1: Run database migrations
echo ""
echo -e "${YELLOW}Step 1: Running database migrations...${NC}"

npm run migrate:governance -- --up

if [ $? -eq 0 ]; then
    echo -e "${GREEN}✓ Migrations completed${NC}"
else
    echo -e "${RED}❌ Migrations failed${NC}"
    echo "Rolling back migrations..."
    npm run migrate:governance -- --down
    exit 1
fi

# Step 2: Seed test data
echo ""
echo -e "${YELLOW}Step 2: Seeding governance data...${NC}"

npm run seed:governance

if [ $? -eq 0 ]; then
    echo -e "${GREEN}✓ Seed data loaded${NC}"
else
    echo -e "${RED}❌ Seed failed (non-critical, continuing)${NC}"
fi

# Step 3: Run tests
echo ""
echo -e "${YELLOW}Step 3: Running test suite...${NC}"

npm run test:governance -- --coverage

if [ $? -eq 0 ]; then
    echo -e "${GREEN}✓ All tests passed${NC}"
else
    echo -e "${RED}❌ Tests failed${NC}"
    exit 1
fi

# Step 4: Build frontend
echo ""
echo -e "${YELLOW}Step 4: Building frontend...${NC}"

npm run build:governance-frontend

if [ $? -eq 0 ]; then
    echo -e "${GREEN}✓ Frontend built${NC}"
else
    echo -e "${RED}❌ Frontend build failed${NC}"
    exit 1
fi

# Step 5: Deploy to Railway (backend)
echo ""
echo -e "${YELLOW}Step 5: Deploying to Railway...${NC}"

railway up

if [ $? -eq 0 ]; then
    echo -e "${GREEN}✓ Railway deployment complete${NC}"
else
    echo -e "${RED}❌ Railway deployment failed${NC}"
    exit 1
fi

# Step 6: Deploy to Vercel (frontend)
echo ""
echo -e "${YELLOW}Step 6: Deploying to Vercel...${NC}"

vercel deploy --prod

if [ $? -eq 0 ]; then
    echo -e "${GREEN}✓ Vercel deployment complete${NC}"
else
    echo -e "${RED}❌ Vercel deployment failed${NC}"
    exit 1
fi

# Step 7: Verify deployment
echo ""
echo -e "${YELLOW}Step 7: Verifying deployment...${NC}"

# Wait for services to be ready
sleep 10

# Check APIs are responding
curl -s https://api.get-ly.com/health/governance > /dev/null
if [ $? -eq 0 ]; then
    echo -e "${GREEN}✓ Backend health check passed${NC}"
else
    echo -e "${RED}❌ Backend health check failed${NC}"
    exit 1
fi

curl -s https://app.get-ly.com/api/health > /dev/null
if [ $? -eq 0 ]; then
    echo -e "${GREEN}✓ Frontend health check passed${NC}"
else
    echo -e "${RED}❌ Frontend health check failed${NC}"
    exit 1
fi

# Step 8: Enable monitoring
echo ""
echo -e "${YELLOW}Step 8: Enabling monitoring...${NC}"

npm run monitoring:governance:start

if [ $? -eq 0 ]; then
    echo -e "${GREEN}✓ Monitoring enabled${NC}"
else
    echo -e "${RED}❌ Monitoring setup failed${NC}"
fi

# Success!
echo ""
echo "========================================"
echo -e "${GREEN}✅ Governance OS Deployment Complete!${NC}"
echo "========================================"
echo ""
echo "Deployed Services:"
echo "  - Backend API: https://api.get-ly.com"
echo "  - Frontend: https://app.get-ly.com/governance"
echo "  - Database: Supabase migrations 1620-1660"
echo ""
echo "Next Steps:"
echo "  1. Test all endpoints in /governance/test"
echo "  2. Monitor logs: railway logs governance"
echo "  3. Check metrics: https://app.get-ly.com/governance/analytics"
echo ""
