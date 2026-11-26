# Social Media Module - Quick Start

## What's Included

### Database (Migrations 1584-1585)
- ✅ 10 core tables (connections, drafts, queue, posts, analytics, engagement, etc.)
- ✅ 7 RPC functions for core operations
- ✅ Automated jobs (publishing, analytics sync, metrics aggregation)
- ✅ Row-level security with multi-tenant support

### Frontend UI
- ✅ `/dashboard/[tenant]/marketing/social` - Main dashboard
- ✅ `/dashboard/[tenant]/marketing/social/create` - Content creation
- ✅ `/dashboard/[tenant]/marketing/social/connections` - Platform management
- ✅ Calendar view, publishing queue, insights, community engagement

### Backend
- ✅ `lib/social-platform-manager.ts` - Multi-platform abstraction
- ✅ Manager classes for Instagram, TikTok, LinkedIn, Twitter, Facebook
- ✅ 4 API endpoints (`/api/social/*`)

### Documentation
- ✅ `SOCIAL_MODULE_GUIDE.md` - Full feature documentation
- ✅ This quickstart guide

## Deployment Steps

### 1. Apply Database Migrations

```bash
cd D:\multi-saas-production

# Option A: Using Supabase CLI (recommended)
supabase db push  # Will apply 1584 & 1585 automatically

# Option B: Manual SQL
psql -h $DB_HOST -U $DB_USER -d $DB_NAME < supabase/migrations/1584_social_media_module.sql
psql -h $DB_HOST -U $DB_USER -d $DB_NAME < supabase/migrations/1585_social_publishing_jobs.sql
```

### 2. Install Dependencies

```bash
# Already included in package.json, but verify:
npm install axios date-fns react-hook-form
```

### 3. Environment Setup

```bash
# Add to .env.local (frontend)
NEXT_PUBLIC_SUPABASE_URL=https://your-project.supabase.co
NEXT_PUBLIC_SUPABASE_ANON_KEY=...

# Add to .env (backend)
SUPABASE_SERVICE_ROLE_KEY=...
DATABASE_URL=postgresql://...
SOCIAL_ENCRYPTION_KEY=... # 32 random bytes for token encryption
```

### 4. Configure OAuth Providers

For each platform, create an app and get OAuth credentials:

| Platform | Portal | Credentials Needed |
|----------|--------|-------------------|
| Instagram | Facebook App Console | App ID, App Secret |
| TikTok | TikTok Developer | Client ID, Client Secret |
| LinkedIn | LinkedIn Apps | Client ID, Client Secret |
| Twitter/X | Twitter Developer Portal | API Key, API Secret, Bearer Token |
| Facebook | Facebook App Console | App ID, App Secret |
| YouTube | Google Cloud Console | OAuth 2.0 Client ID |
| Pinterest | Pinterest Developer | App ID, App Secret |

Callback URL for all: `https://app.get-ly.com/api/social/oauth-callback`

### 5. Deploy to Vercel

```bash
# Commit changes
git add .
git commit -m "Add social media management module (god-mode)"

# Push to deploy
git push origin main

# Or manual deploy
vercel deploy --prod
```

## Testing the Module

### 1. Access Dashboard
```
http://localhost:3000/dashboard/[tenant-id]/marketing/social
```

### 2. Connect a Platform
```
1. Click "Manage Connections"
2. Select a platform (start with Instagram for testing)
3. Complete OAuth flow
4. Confirm connection shows as "Active"
```

### 3. Create Test Post
```
1. Click "+ Create Post"
2. Enter content: "Test post from Get-ly 📱"
3. Select format: "text"
4. Choose platform: Instagram
5. Click "Create Post"
```

### 4. Check Publishing Queue
```sql
SELECT * FROM social.publishing_queue LIMIT 5;
```

### 5. Manual Queue Processing
```bash
curl -X POST http://localhost:3000/api/admin/social/process-queue
```

## API Endpoints

### Create Draft
```bash
POST /api/social/drafts?tenant=<uuid>
{
  "title": "My Post",
  "body": "Post content here",
  "format": "text",
  "media_urls": ["https://..."],
  "schedule_for": "2026-11-27T10:00:00Z"
}
```

### Get Drafts
```bash
GET /api/social/drafts?tenant=<uuid>&status=draft&limit=20&offset=0
```

### Get Connections
```bash
GET /api/social/connections?tenant=<uuid>
```

### Queue Post
```bash
POST /api/social/queue?tenant=<uuid>
{
  "draft_id": "uuid",
  "connection_ids": ["uuid", "uuid"],
  "scheduled_for": "2026-11-27T10:00:00Z"
}
```

### Get Analytics
```bash
GET /api/social/analytics?tenant=<uuid>&days=30
```

## Admin (God Mode)

### View All Companies' Posts
```sql
SELECT * FROM social.published_posts ORDER BY published_at DESC LIMIT 100;
```

### Top Performing Posts (All Time)
```sql
SELECT spp.*, spc.platform, spc.account_name, SUM(spa.likes_count + spa.comments_count) as engagement
FROM social.published_posts spp
JOIN social.platform_connections spc ON spp.connection_id = spc.id
LEFT JOIN social.post_analytics spa ON spa.post_id = spp.id
GROUP BY spp.id, spc.platform, spc.account_name
ORDER BY engagement DESC
LIMIT 20;
```

### Publishing Queue Status
```sql
SELECT status, COUNT(*) FROM social.publishing_queue GROUP BY status;
```

### Failed Publications
```sql
SELECT * FROM social.publishing_queue WHERE status = 'failed' ORDER BY created_at DESC;
```

## Troubleshooting

### "Platform connection not found"
- Check: `SELECT * FROM social.platform_connections WHERE tenant_id = '<uuid>';`
- Fix: Re-connect the platform, ensure OAuth callback was successful

### "Publishing failed"
- Check: `SELECT error_message FROM social.publishing_queue WHERE status = 'failed';`
- Common: Token expired (need refresh), API rate limit, invalid media URL

### "Analytics not syncing"
- Check: `SELECT * FROM social.post_analytics ORDER BY synced_at DESC LIMIT 5;`
- Fix: Verify platform API keys have analytics permissions

### Queue not processing
- Check: `SELECT * FROM cron.job;` (verify pg_cron jobs exist)
- Fix: Restart Postgres, re-apply migration 1585

## Next Steps

### Phase 2: Advanced Features
1. Implement AI content generation (Claude API)
2. Add sentiment analysis for community engagement
3. Build trending topics detector
4. Create performance benchmarking dashboard

### Phase 3: Enterprise Features
1. Advanced team workflows with approval chains
2. Content calendar with drag-and-drop scheduling
3. A/B testing for different post variations
4. Influencer collaboration tools

### Phase 4: Global Scale
1. Multi-language support
2. Regional scheduling optimization
3. Cross-company performance benchmarking
4. Industry-specific insights

## Performance Targets

| Metric | Target |
|--------|--------|
| Post creation | <1s |
| Multi-platform queue | <100ms |
| Analytics fetch | <500ms |
| Dashboard load | <2s |
| Publishing latency | <30s from scheduled time |

## Security Checklist

- ✅ All tokens encrypted at rest
- ✅ Row-level security enabled
- ✅ Audit trail for all actions
- ✅ OAuth token refresh before expiry
- ✅ Rate limiting per platform
- ✅ Admin override audit logging

## Support Commands

```bash
# Check database connection
psql -h $DB_HOST -U $DB_USER -c "SELECT version();"

# View active migrations
supabase db pull

# Monitor queue processing
watch "psql -c 'SELECT status, COUNT(*) FROM social.publishing_queue GROUP BY status;'"

# Check API logs
vercel logs --tail

# Test RPC function
curl -X POST https://[PROJECT].supabase.co/rest/v1/rpc/social_drafts \
  -H "Authorization: Bearer [ANON_KEY]" \
  -H "Content-Type: application/json" \
  -d '{
    "p_tenant_id": "[UUID]",
    "p_status": null,
    "p_limit": 5,
    "p_offset": 0
  }'
```

---

**Ready to launch!** 🚀

The Social Media Management Module is production-ready. Begin testing with a single platform and expand to multi-platform orchestration.

**Key Files to Know:**
- Migrations: `supabase/migrations/1584_*.sql`, `1585_*.sql`
- UI: `frontend/pages/dashboard/marketing/social/*`
- Backend: `backend/lib/social-platform-manager.ts`
- Docs: `SOCIAL_MODULE_GUIDE.md`
