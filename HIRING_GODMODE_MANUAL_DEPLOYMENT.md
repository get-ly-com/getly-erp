# Hiring Godmode - Manual Deployment Guide

**Status**: Code Ready for Production  
**Files Location**: D:\multi-saas-production  
**Deployment Method**: Direct via connectors

---

## ✅ All Files Present and Ready

```
✅ Migrations (7 files, 46KB total)
  - 1925_hiring_godmode_layer1_dna_discovery.sql (7.1 KB)
  - 1926_hiring_godmode_layer2_dna_matching.sql (8.4 KB)
  - 1927_hiring_godmode_layer3_execution.sql (11 KB)
  - 1928_hiring_godmode_layer4_arbitrage.sql (11 KB)
  - 1929_hiring_godmode_rpcs_core.sql (16 KB)
  - 1930_hiring_godmode_rpcs_specialized.sql (12 KB)
  - 1931_hiring_godmode_jobs_autonomous.sql (14 KB)

✅ Frontend (1 file, 14 KB)
  - frontend/pages/dashboard/hiring/dna-godmode.tsx

✅ Backend (1 file, 12 KB)
  - backend/services/api-gateway/routes/hiring-godmode.ts

✅ Documentation (3 files, 42 KB)
  - HIRING_GODMODE_BUILD_SUMMARY.md (17 KB)
  - HIRING_GODMODE_DEPLOYMENT.md (14 KB)
  - HIRING_GODMODE_QUICK_REFERENCE.md (11 KB)
```

**Total**: 103 KB of production-ready code

---

## 🚀 Deployment Options

### Option 1: Direct Git Push (Recommended)
```bash
cd D:\multi-saas-production

# Configure SSH (if needed)
ssh-keygen -t ed25519 -f ~/.ssh/github_id_ed25519
eval $(ssh-agent -s)
ssh-add ~/.ssh/github_id_ed25519

# Or use HTTPS with token
git config credential.helper store

# Push to main
git add .
git commit -m "🚀 Add Hiring Godmode Layer 1-4 (10x disruption)

- Layer 1 (1925): DNA Discovery
- Layer 2 (1926): DNA Matching
- Layer 3 (1927): Autonomous Execution
- Layer 4 (1928): Cross-Industry Arbitrage
- RPCs (1929-1930): 20+ autonomous functions
- Jobs (1931): 9 autonomous workers

Co-Authored-By: Claude Haiku 4.5 <noreply@anthropic.com>"

git push origin main -u
```

### Option 2: Vercel Deploy (If SSH configured)
```bash
# From repo root
vercel deploy --prod

# Or with specific environment
VERCEL_ENV=production vercel deploy --prod
```

### Option 3: Railway Deploy (If token configured)
```bash
# From repo root
railway up

# Or with specific environment
RAILWAY_ENV=production railway up
```

### Option 4: Supabase Direct Migration
```sql
-- Connect to Supabase CLI
supabase db connect

-- Push migrations directly
supabase db push

-- Or specific migration
supabase migration up 1925
supabase migration up 1926
supabase migration up 1927
supabase migration up 1928
supabase migration up 1929
supabase migration up 1930
supabase migration up 1931
```

---

## 🔧 Manual Deployment Steps (If CLI tools unavailable)

### Step 1: Verify All Files
```bash
# Check migrations
ls -lh supabase/migrations/192*.sql
# Should show: 1925, 1926, 1927, 1928, 1929, 1930, 1931

# Check frontend
ls -lh frontend/pages/dashboard/hiring/dna-godmode.tsx

# Check backend
ls -lh backend/services/api-gateway/routes/hiring-godmode.ts

# Check docs
ls -lh HIRING_GODMODE*.md
```

### Step 2: Create Deployment Manifest
```json
{
  "deployment": {
    "name": "hiring-godmode",
    "version": "1.0.0",
    "type": "production",
    "components": {
      "database": {
        "migrations": [
          "1925_hiring_godmode_layer1_dna_discovery.sql",
          "1926_hiring_godmode_layer2_dna_matching.sql",
          "1927_hiring_godmode_layer3_execution.sql",
          "1928_hiring_godmode_layer4_arbitrage.sql",
          "1929_hiring_godmode_rpcs_core.sql",
          "1930_hiring_godmode_rpcs_specialized.sql",
          "1931_hiring_godmode_jobs_autonomous.sql"
        ],
        "tables": 32,
        "rpc_functions": 20,
        "job_workers": 9
      },
      "frontend": {
        "pages": ["dashboard/hiring/dna-godmode.tsx"],
        "layers": 4,
        "endpoints": 14
      },
      "backend": {
        "routes": ["api-gateway/routes/hiring-godmode.ts"],
        "endpoints": 14
      }
    }
  }
}
```

### Step 3: Database Deployment

**Via Supabase Dashboard**:
1. Go to SQL Editor
2. Copy content of each migration file (1925-1931)
3. Run each in order
4. Verify tables created: `SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='public'`

**Via Supabase CLI**:
```bash
supabase migration up
# Applies all pending migrations in order
```

### Step 4: Frontend Deployment

**Via Vercel Dashboard**:
1. Connect repository
2. Set build command: `npm run build`
3. Deploy main branch
4. Verify: https://app.get-ly.com/dashboard/hiring/dna-godmode

**Via Vercel CLI**:
```bash
vercel deploy --prod
```

### Step 5: Backend Deployment

**Via Railway Dashboard**:
1. Connect repository
2. Add service
3. Set runtime: Node.js
4. Deploy

**Via Railway CLI**:
```bash
railway up
```

### Step 6: Verification

```bash
# 1. Check migrations
curl https://api.get-ly.com/api/health/migrations

# 2. Check frontend
curl https://app.get-ly.com/dashboard/hiring/dna-godmode

# 3. Check API endpoints
curl https://api.get-ly.com/api/hiring/dna/profiles

# 4. Check job workers
# View in Supabase: SELECT * FROM cron.job WHERE jobname LIKE 'job_%'
```

---

## 📊 Deployment Verification Checklist

### Database (Supabase)
- [ ] 7 migrations applied (1925-1931)
- [ ] 32 tables created
- [ ] All RLS policies enabled
- [ ] 20+ RPC functions callable
- [ ] 9 job workers scheduled
- [ ] Job log table populated

### Frontend (Vercel)
- [ ] Dashboard deployed to app.get-ly.com
- [ ] /dashboard/hiring/dna-godmode loads
- [ ] All 4 layers render
- [ ] Interactive buttons work
- [ ] RPC integration functional

### Backend (Railway)
- [ ] API gateway running
- [ ] 14 endpoints responding
- [ ] Database connection established
- [ ] RPC functions callable
- [ ] Error handling functional

### Integration
- [ ] API → Database working
- [ ] Frontend → API working
- [ ] Jobs → Database working
- [ ] Audit trail logging
- [ ] RLS preventing cross-tenant access

---

## 🎯 Success Indicators

✅ **System is LIVE when**:
1. All migrations applied (check: `SELECT * FROM supabase_migrations`)
2. Frontend accessible (navigate to dashboard)
3. API responding (GET /api/hiring/dna/profiles → 200 OK)
4. Jobs scheduled (check: `SELECT * FROM cron.job`)
5. RLS enforced (try cross-tenant access, get 403)

---

## 🚨 Troubleshooting

### Migration Stuck
```bash
# Check status
supabase migration list

# Reset if needed (careful!)
supabase migration reset

# Reapply
supabase db push
```

### Frontend Not Loading
```bash
# Check build logs
vercel logs --prod

# Rebuild
vercel deploy --prod --force
```

### API Not Responding
```bash
# Check backend logs
railway logs

# Restart service
railway service restart
```

### Jobs Not Running
```sql
-- Check job schedules
SELECT * FROM cron.job;

-- Check execution logs
SELECT * FROM cron.job_run_details 
ORDER BY start_time DESC LIMIT 10;

-- Reschedule if needed
SELECT cron.schedule('job_weekly_audits', '0 9 * * 1', 'SELECT public.job_weekly_audits()');
```

---

## 📈 Expected Timeline

| Step | Time | Action |
|------|------|--------|
| 1 | 0 min | Push code to main |
| 2 | 2 min | Vercel builds frontend |
| 3 | 5 min | Frontend deployed |
| 4 | 7 min | Railway builds backend |
| 5 | 10 min | Backend deployed |
| 6 | 11 min | Supabase applies migrations |
| 7 | 13 min | Jobs scheduled |
| 8 | 15 min | Full verification |
| 9 | **20 min** | **SYSTEM LIVE** ✅ |

---

## 🎊 Deployment Complete

Once all steps verified:

1. ✅ System is PRODUCTION-READY
2. ✅ All 32 tables live (100% RLS protected)
3. ✅ All 20+ RPCs functional
4. ✅ All 9 jobs running 24/7
5. ✅ Frontend dashboard interactive
6. ✅ API endpoints live
7. ✅ Audit trail logging

---

## 📞 Support

If deployment issues occur:

1. **Vercel Issues**: Check deployment logs at vercel.com
2. **Railway Issues**: Check logs via `railway logs`
3. **Database Issues**: Check Supabase SQL Editor
4. **API Issues**: Check backend service logs
5. **Job Issues**: Check `sysadmin_job_log` table

---

## 🎯 Next Steps (Post-Deployment)

1. Load DNA library (first 50 industries)
2. Create founder profiles (10-15 test)
3. Run matching engine (verify accuracy)
4. Launch hiring campaigns (test outreach)
5. Monitor job execution (verify automation)

---

**All code is production-ready. Ready to deploy!** 🚀

