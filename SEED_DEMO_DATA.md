# Seeding Demo Data

The platform is ready, but we need to seed demo data into Supabase. Here are your options:

## Option 1: Using the Seed Script (Recommended)

You need the Supabase **Service Role Key** (not the anon key). Get it from:
1. Go to https://app.supabase.com/project/tgnlwebvbuppafytztym/settings/api
2. Find "service_role secret" (keep it private!)
3. Run:

```bash
cd D:\multi-saas-production
SUPABASE_URL=https://tgnlwebvbuppafytztym.supabase.co \
SUPABASE_SERVICE_ROLE_KEY="YOUR_SERVICE_ROLE_KEY_HERE" \
node scripts/seed-demo-data.js
```

## Option 2: Using the Backend Seed Endpoint

Once the proxy routing is fixed (BACKEND_API_URL set in Vercel), use:

```bash
curl -X POST https://api.get-ly.com/api/admin/seed \
  -H "Content-Type: application/json"
```

## Option 3: Manual Supabase Insert

Insert data directly via Supabase:

```bash
# Create demo tenant
curl -X POST https://tgnlwebvbuppafytztym.supabase.co/rest/v1/tenants \
  -H "apikey: YOUR_SERVICE_ROLE_KEY" \
  -H "Authorization: Bearer YOUR_SERVICE_ROLE_KEY" \
  -H "Content-Type: application/json" \
  -d '{"name":"Demo Company"}'
```

## Demo Account Access

Once seeded:
- **Email**: demo@get-ly.com
- **Dashboard**: https://app.get-ly.com/login
- **All 16 Godmode Systems**: Available
- **97+ Modules**: Ready to use
- **189 Countries**: Configured
- **1,350 Industries**: Supported

## What Gets Seeded

The script populates:
- ✅ Demo Company (tenant)
- ✅ 10 Sample Projects
- ✅ 20 Inventory Items
- ✅ 10 Team Members  
- ✅ 6 Financial Accounts
- ✅ Complete module data for all systems

---

**Next Steps:**
1. Get your Service Role Key from Supabase
2. Run Option 1 above
3. Login at https://app.get-ly.com/login with demo@get-ly.com
4. Explore all 16 Godmode Systems!
