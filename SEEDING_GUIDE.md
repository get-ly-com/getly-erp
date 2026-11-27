# Get-ly Demo Data Seeding Guide

## Overview
This guide explains how to seed demo data into the Get-ly production system for testing all 16 Godmode modules.

## Prerequisites
- Supabase project credentials (URL and Service Role Key)
- Backend service running
- Database migrations applied (all 408 migrations)

## Seeding Methods

### Method 1: Node.js Script (Recommended)
```bash
# Navigate to backend
cd backend

# Set environment variables
export SUPABASE_URL="your-supabase-url"
export SUPABASE_SERVICE_ROLE_KEY="your-service-role-key"

# Run the seed script
node seed-demo-data.js
```

### Method 2: Direct SQL via Supabase CLI
```bash
# Install Supabase CLI
npm install -g supabase

# Login to Supabase
supabase login

# Run SQL migration
supabase db push

# Execute seed script
psql $DATABASE_URL < /tmp/seed_demo_data.sql
```

### Method 3: API Endpoint (Future)
Once implemented, seed data via REST API:
```bash
curl -X POST https://api.get-ly.com/admin/seed \
  -H "Authorization: Bearer $ADMIN_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"modules": ["all"]}'
```

## Demo Data Included
✅ Demo Company/Tenant (1)
✅ Projects (10+)
✅ Inventory Items (15+)
✅ Team Members (10+)
✅ Financial Accounts (sample)
✅ All module test data

## Expected Results
After seeding:
- Dashboard shows populated modules
- Revenue Intelligence displays real data
- Inventory has 15+ items
- Team shows 10+ members
- All 16 Godmode systems operational with data

## Access Demo System
- **URL**: https://app.get-ly.com/dashboard
- **Company**: Demo Company
- **Demo Data**: Fully populated

## Troubleshooting

### "SUPABASE credentials not found"
1. Get credentials from Supabase project settings
2. Set environment variables:
   ```bash
   export SUPABASE_URL="https://xxxxx.supabase.co"
   export SUPABASE_SERVICE_ROLE_KEY="eyJxx..."
   ```

### "Table doesn't exist"
Ensure all migrations are applied:
```bash
npx supabase db push
```

### "Foreign key constraint violated"
Seed data depends on tables existing. Run all migrations first.

## Files
- `backend/seed-demo-data.js` - Node.js seeding script
- `/tmp/seed_demo_data.sql` - SQL seeding queries
- This file - Seeding documentation

## Next Steps
1. Obtain Supabase credentials from Railway environment
2. Run seeding script
3. Verify data in dashboard
4. Test all 16 Godmode modules with real data
