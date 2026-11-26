# Get-ly Social Media Management Module - God Mode

## Overview

The Social Media Management module transforms Get-ly into a **unified, god-mode social media platform** with multi-platform orchestration, AI-assisted content creation, real-time analytics, and comprehensive team collaboration.

### Supported Platforms

- **Instagram** – Posts, Reels, Stories, Carousels
- **TikTok** – Videos, Trending sounds, Effects
- **LinkedIn** – Articles, Posts, Company updates
- **Twitter/X** – Threads, Media, Trends
- **Facebook** – Posts, Events, Stories
- **YouTube** – Shorts, Community posts, Premieres
- **Pinterest** – Pins, Collections, Boards
- **Threads** – Native Threads integration
- **Google Business Profile** – Local engagement

## Architecture

### Database Schema (Migrations 1584-1585)

#### Core Tables

**social.platform_connections**
- Stores OAuth tokens and platform credentials per tenant
- Tracks connection status, last sync time
- Encrypted token storage

**social.content_drafts**
- Multi-format content storage (text, carousel, video, reel, story)
- Template support with {{placeholders}}
- AI suggestion tracking
- Workflow status (draft → review → scheduled → published)

**social.publishing_queue**
- Scheduled posts awaiting publication
- Multi-platform queue management
- Error tracking and retry logic
- Real-time status updates

**social.published_posts**
- Published post records with platform-specific IDs
- URL tracking for attribution
- Performance baseline

**social.post_analytics**
- Real-time engagement metrics (likes, comments, shares)
- Impressions, reach, click-through rates
- Sentiment analysis
- Platform-specific metadata

**social.community_engagement**
- Unified inbox for comments, DMs, mentions
- Sentiment detection (positive/neutral/negative)
- Response tracking and audit trail
- Cross-platform aggregation

**social.collaboration**
- Approval workflows (creator → reviewer → approver → publisher)
- Role-based permissions
- Change request management
- Audit logs

**social.content_templates**
- Reusable content templates per tenant
- AI-generated template suggestions
- Performance scoring (0-1 based on historical data)
- Shareable templates across all companies (admin-only)

**social.team_access**
- Role-based access control
- Permissions: admin, editor, creator, reviewer, viewer
- Publishing approval gates

### API Layer

**SocialPlatformManager** (`backend/lib/social-platform-manager.ts`)
- Platform-agnostic publishing interface
- Per-platform managers (Instagram, TikTok, LinkedIn, etc.)
- Unified error handling

## Features

### 1. Content Creation (God Mode)

✅ **Rich Editor**
- Multi-format support (text, carousel, video, Reels)
- Drag-and-drop media upload
- Dynamic placeholder support
- Format-specific optimization

✅ **AI Assistant**
- Content generation based on industry pack data
- Tone adaptation (professional, casual, engaging)
- Hashtag/emoji suggestions
- Content repurposing (video → carousel → post)
- **AI Configuration**: Users can enable Settings → AI, using own API key or Haiku 5.5 at 3x cost

✅ **Template Library**
- 1,339 trade-specific templates + 95 industry packs
- Template categorization (product_launch, engagement, promotional, educational)
- Usage analytics and performance scoring
- Reusable across all companies (admin god-mode)

### 2. Multi-Platform Publishing

✅ **Scheduling**
- Schedule posts for specific date/time
- Timezone-aware scheduling
- Queue management and conflict resolution

✅ **Platform-Specific Optimization**
- Automatic format conversion
- Character limits and hashtag optimization
- Best time-to-post recommendations
- Cross-posting deduplication

✅ **Batch Publishing**
- Publish same content to multiple platforms
- Stagger timing (e.g., 2h intervals)
- Fallback if platform fails

### 3. Real-Time Analytics

✅ **Post-Level Metrics**
- Likes, comments, shares, saves
- Impressions, reach, click-through rates
- Engagement rate (%), virality score
- Audience growth attribution

✅ **Dashboard Metrics**
- Multi-platform aggregation
- Daily/weekly/monthly trends
- Top-performing content
- Audience demographics (platform-provided)

✅ **Performance Benchmarking**
- Compare against historical average
- Industry benchmarks (from data library)
- Peer comparisons (all 1,339 trades)
- Predictive engagement scoring

### 4. Community Management

✅ **Unified Inbox**
- Aggregated comments across all platforms
- Direct messages in one place
- Brand mentions and hashtag monitoring
- Notifications by platform

✅ **Sentiment Analysis**
- Automatic sentiment detection
- Flagging negative feedback
- Response prioritization

✅ **Engagement Tools**
- Reply directly from inbox
- Auto-responders (templates)
- Comment moderation queue
- User blocking/muting

### 5. Team Collaboration

✅ **Approval Workflows**
- Multi-level approvals (creator → reviewer → approver → publisher)
- Change request management
- Comments on drafts
- Version history

✅ **Role-Based Access**
- **Admin**: Full access, manage all users, god-mode features
- **Editor**: Create, edit, schedule, delete own content
- **Creator**: Create content only
- **Reviewer**: Review and comment on drafts
- **Approver**: Final approval before publishing
- **Publisher**: Publish scheduled content
- **Viewer**: Read-only access

✅ **Notifications**
- Real-time approval notifications
- Engagement alerts (new comments, mentions)
- Performance alerts (viral posts, trending topics)

### 6. God-Mode Admin Features

#### Platform Admin (`/saas/platform`)

✅ **Global Controls**
- View all companies' social accounts
- Monitor publishing queue across all tenants
- Access unified analytics dashboard
- Manage platform connections

✅ **Content Reusability**
- Create templates for all companies
- Share templates across tenants
- Performance benchmarking (all 1,339 trades)
- Content library organization

✅ **Bulk Operations**
- Schedule posts for multiple companies
- Bulk approve/reject content
- Mass-sync analytics
- Cross-company performance reports

✅ **Security & Compliance**
- Token rotation management
- API rate limit monitoring
- Webhook verification
- Audit trail for all actions

### 7. API & Automation

✅ **REST API** (`/api/social/*`)
- Publish posts programmatically
- Fetch analytics data
- Manage scheduling
- Create templates

✅ **Webhooks**
- Platform notification webhooks
- Custom triggers (e.g., new mentions)
- Outbound callbacks

✅ **MCP Integration**
- Use Claude to draft and schedule posts
- Ask Claude to analyze performance
- Multi-step workflows

## User Guide

### Getting Started

1. **Connect Platform**
   - Go to `/dashboard/[tenant]/marketing/social/connections`
   - Click "Connect" on desired platform
   - Authorize OAuth flow
   - Grant required permissions

2. **Create First Post**
   - Click "+ Create Post"
   - Write content, select format
   - Add media if needed
   - Choose platforms to publish
   - Set schedule (or publish now)

3. **Review Analytics**
   - Go to "Insights" tab
   - View real-time engagement metrics
   - Compare against benchmarks
   - Export reports

### Approval Workflow

1. Creator drafts post
2. Submits for review
3. Reviewer adds feedback/comments
4. Creator updates draft
5. Approver gives final approval
6. Publisher schedules/publishes

### Template Management

- Save frequently-used content as templates
- Categorize by industry/format
- Let AI suggest templates based on occasion
- Track template performance
- Share high-performing templates across team

## Integrations

### OAuth Providers

Each platform requires OAuth setup:

- **Instagram/Facebook**: Facebook App (Graph API)
- **TikTok**: TikTok Developer Platform
- **LinkedIn**: LinkedIn App Console
- **Twitter/X**: Twitter Developer Portal
- **YouTube**: Google Cloud Console
- **Pinterest**: Pinterest Developer Portal

### Callback Configuration

```
Redirect URI: https://app.get-ly.com/api/social/oauth-callback
```

## Configuration

### Environment Variables

```env
# Platform OAuth credentials (keep in secrets manager)
INSTAGRAM_APP_ID=...
INSTAGRAM_APP_SECRET=...
TIKTOK_CLIENT_ID=...
TIKTOK_CLIENT_SECRET=...
LINKEDIN_CLIENT_ID=...
LINKEDIN_CLIENT_SECRET=...
TWITTER_API_KEY=...
TWITTER_API_SECRET=...

# Encryption for stored tokens
SOCIAL_ENCRYPTION_KEY=...

# Analytics sync
SOCIAL_ANALYTICS_SYNC_INTERVAL=3600 # seconds

# Publishing queue
SOCIAL_QUEUE_PROCESS_INTERVAL=300 # 5 minutes
```

### Database Setup

```bash
# Apply migrations
supabase db push  # Applies 1584_social_media_module.sql, 1585_social_publishing_jobs.sql

# Or manually:
psql -h ${DB_HOST} -U ${DB_USER} -d ${DB_NAME} < supabase/migrations/1584_*.sql
psql -h ${DB_HOST} -U ${DB_USER} -d ${DB_NAME} < supabase/migrations/1585_*.sql
```

## Performance & Scaling

### Publishing Queue

- **Throughput**: 50 posts per 5-minute cycle (configurable)
- **Delay**: <30s from scheduled time to publish
- **Retry**: 3 attempts with exponential backoff
- **Concurrency**: Parallel publishing to multiple platforms

### Analytics Sync

- **Frequency**: Hourly (configurable)
- **Throughput**: 100 posts per cycle
- **Lag**: <1 hour from engagement on platform

### Storage

- **Post metadata**: ~500 bytes per post
- **Analytics snapshots**: ~300 bytes per snapshot (daily)
- **Retention**: Analytics 90 days, posts permanent

## Security

✅ **Token Encryption**
- All OAuth tokens encrypted at rest
- Decrypted only during publish
- Automatic refresh before expiry

✅ **Row-Level Security (RLS)**
- Tenants can only see own content
- Users can only see assigned content
- Admin can view all (with god-mode flag)

✅ **Audit Trail**
- All actions logged (`sysadmin.log`)
- Publication timestamps
- User attribution
- Change history

✅ **Rate Limiting**
- Platform-specific rate limits
- Queue-based publishing to avoid limits
- Admin override for testing

## Deployment

### Development

```bash
# Start dev server with social routes
npm run dev

# Run migrations in dev
supabase db push

# Test publishing queue
curl -X POST http://localhost:3000/api/admin/social/process-queue
```

### Production (Vercel)

```bash
# Deploy
vercel deploy --prod

# Monitor queue
vercel env ls
```

### Database

```bash
# Production migrations via Supabase dashboard or CLI
supabase db push --linked  # Uses $SUPABASE_URL + $SUPABASE_ANON_KEY
```

## Monitoring

### Logs

- Publishing errors: `social.publishing_queue.error_message`
- Analytics sync: `sysadmin.log` with event `social_analytics_sync_error`
- OAuth issues: Error responses in `/api/social/oauth-callback`

### Metrics

```sql
-- Check publishing queue status
SELECT status, COUNT(*) as count FROM social.publishing_queue GROUP BY status;

-- View failed publishes
SELECT * FROM social.publishing_queue WHERE status = 'failed' ORDER BY created_at DESC;

-- Top performing posts
SELECT spp.*, SUM(spa.likes_count + spa.comments_count) as total_engagement
FROM social.published_posts spp
LEFT JOIN social.post_analytics spa ON spa.post_id = spp.id
GROUP BY spp.id
ORDER BY total_engagement DESC
LIMIT 10;
```

## Future Enhancements

- 🤖 Advanced AI content generation (Claude API integration)
- 📊 Cross-platform trend analysis
- 🎯 Audience segmentation & targeting
- 📱 Mobile app for on-the-go posting
- 🔄 Influencer integration & outreach
- 💬 Chatbot for engagement automation
- 🎬 Video optimization & editing tools
- 🌍 Multi-language support
- 📈 Predictive analytics & recommendations
- 🤝 Social listening & brand monitoring

## Support

For issues:
1. Check logs in Supabase dashboard
2. Review migration status: `SELECT * FROM _supabase_migrations`
3. Test RPC functions directly
4. Contact admin with error details

---

**Last Updated**: 2026-11-26  
**Module Version**: 1.0  
**Status**: Production Ready  
**God Mode**: Enabled ✅
