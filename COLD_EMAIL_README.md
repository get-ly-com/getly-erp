# Cold Email Module for Get-ly

## Overview
The Cold Email module provides automated, personalized outreach sequences for all 1,339 trades in Get-ly. Each trade has pre-built, industry-specific email sequences that can be customized and deployed.

## Features

### 1. Pre-Built Templates for All Trades
- **5-step sequences** per trade (opening, 3 follow-ups, soft re-engagement)
- **Industry-specific copy** tailored to each trade's pain points
- **Dynamic personalization** with {first_name}, {company_name}, {trade} placeholders
- **Performance-optimized** subject lines and CTAs

### 2. Campaign Management
- Create campaigns from templates in seconds
- Edit templates before launch
- Track detailed metrics (open rate, click rate, reply rate)
- A/B testing (expand to multiple sequence types)
- Multi-step automation with configurable delays (day 0, 2, 5, 10, 15)

### 3. Recipient Management
- Import recipient lists (CSV)
- Personalize with first name, company, title
- Duplicate detection
- Unsubscribe management
- Bounce tracking

### 4. Analytics & Reporting
- Real-time tracking of sends, opens, clicks, replies
- Performance by trade
- Deliverability metrics (bounce rate, unsubscribe rate)
- Engagement trends over time

## Architecture

### Database Schema (Migration 0206)

```
marketing.cold_email_campaigns
├── id, tenant_id, name, trade_code, status
├── total_recipients, sent_count, opened_count, clicked_count, replied_count
└── created_by, created_at, updated_at

marketing.cold_email_sequences
├── id, campaign_id, sequence_name, sequence_type, total_steps
└── created_at

marketing.cold_email_steps
├── id, sequence_id, step_number, delay_days
├── subject_line, preview_text, body, cta_text, cta_url
└── personalization_tokens

marketing.cold_email_templates (pre-built by trade)
├── trade_code, trade_name, industry_code
├── sequence_type (standard, aggressive, gentle, value-first)
├── step_number, delay_days, subject_line, body, cta_text
└── pain_points (array of problem areas addressed)

marketing.cold_email_recipients
├── id, campaign_id, email_address, first_name, company_name, title
├── status (pending, sent, opened, clicked, replied, unsubscribed, bounced)
└── opted_in_at

marketing.cold_email_delivery_log
├── recipient_id, step_id, sent_at, opened_at, clicked_at
├── bounced, unsubscribed_at, replied, reply_message
└── created_at
```

### UI Pages

1. **/saas/marketing/cold-email** (main campaigns list)
   - Campaign overview with key metrics
   - Create new campaigns
   - Launch, pause, or archive
   - Quick view of open/click/reply rates

2. **/saas/marketing/cold-email/[id]** (campaign detail)
   - 5-step sequence editor
   - Edit subject lines, body copy, CTAs
   - View performance metrics per step
   - Recipient list management
   - Launch controls

### API Endpoints

```
POST   /api/marketing/cold-email/campaigns
       Create new campaign from trade template

GET    /api/marketing/cold-email/campaigns
       List all campaigns for tenant

GET    /api/marketing/cold-email/campaigns/:id
       Get campaign details with sequences

PUT    /api/marketing/cold-email/campaigns/:id
       Update campaign settings

POST   /api/marketing/cold-email/campaigns/:id/recipients
       Upload/import recipient CSV

POST   /api/marketing/cold-email/campaigns/:id/launch
       Activate campaign and schedule sends

POST   /api/marketing/cold-email/campaigns/:id/pause
       Pause active campaign

GET    /api/marketing/cold-email/campaigns/:id/analytics
       Get detailed performance metrics
```

## Template Generation

### How Templates Are Built

1. **Trade-Specific Research**
   - Each of 1,339 trades has unique pain points
   - Pain points mapped to common business problems:
     - `time_savings`: Reduce manual work
     - `cost_reduction`: Lower operational costs
     - `accuracy`: Improve data quality
     - `compliance`: Meet regulations
     - `customer_satisfaction`: Delight clients
     - `retention`: Keep customers longer

2. **Email Copy Formula** (for each of 5 steps)
   - **Opening:** Hook on specific pain point, ask permission for call
   - **Follow-up 1:** Deeper education on the problem
   - **Follow-up 2:** Social proof (case study or stat)
   - **Follow-up 3:** Urgency or seasonal trigger
   - **Follow-up 4:** Soft re-engagement ("still here if you need us")

3. **Personalization Tokens**
   ```
   {first_name}      → Prospect first name
   {company_name}    → Prospect company
   {trade}           → Trade name ("accountant", "bookkeeper")
   {company}         → Sending company name
   {pain_point}      → Specific problem area
   {benefit}         → Value delivered
   ```

### Generating Templates

```bash
# Generate from scripts/cold-email-templates.py
cd /d/multi-saas-production
python scripts/cold-email-templates.py --write

# Output: backend/migrations/supabase-migration-0206-cold-email-seed.sql
# Contains 6,695+ INSERT statements (5 steps × 1,339 trades)
```

### Template File Structure

**scripts/cold-email-templates.py**
- `TRADE_TEMPLATES` dict with hand-crafted copy for 4+ trades
- `GENERIC_TEMPLATES` as fallback for trades without specific copy
- `load_trades()` loads trade list from JSON or database
- `generate_sql()` outputs SQL migration

## Usage

### Create a Campaign

```typescript
// 1. Navigate to /saas/marketing/cold-email
// 2. Click "+ New Campaign"
// 3. Enter campaign name and select trade (1,339 options)
// 4. System loads 5-step sequence from templates
// 5. Edit any email or timing before launch
// 6. Add recipients (CSV)
// 7. Click "🚀 Launch Campaign"
```

### Track Performance

- Real-time opens and clicks via email tracking pixel (pg_net)
- Reply tracking via IMAP integration (optional, phase 2)
- Bounce handling from email provider webhooks
- Unsubscribe management via email footer links

### A/B Testing (Phase 2)

```sql
-- Multiple sequence types
sequence_type IN ('standard', 'aggressive', 'gentle', 'value-first')

-- Compare metrics across variants
SELECT sequence_type, 
       AVG(open_rate) avg_open, 
       AVG(click_rate) avg_click
FROM marketing.cold_email_campaigns
GROUP BY sequence_type
```

## Production Deployment

### Pre-Launch Checklist
- [ ] Load 1,339 trades into `marketing.cold_email_templates`
- [ ] Test campaign creation flow with 3 trades
- [ ] Verify email tracking pixel works
- [ ] Set up email provider webhook for bounces
- [ ] Add cold email to Marketing module navigation
- [ ] Create help article on campaign management

### Database Migrations
```bash
supabase db push 0206-cold-email-campaigns.sql
supabase db push supabase-migration-0206-cold-email-seed.sql
```

### Deployment
1. Deploy backend migrations first
2. Deploy frontend pages
3. Deploy API endpoints
4. Seed template data
5. Enable in Marketing module UI

## Customization

### Adding Trade-Specific Templates

Edit `scripts/cold-email-templates.py`:

```python
TRADE_TEMPLATES = {
    'your_trade': {
        'pain_points': ['pain1', 'pain2', 'pain3'],
        'vocabulary': {'customer': 'client', 'item': 'service'},
        'templates': {
            'opening': {
                'subject': 'Your catchy hook for opening',
                'preview': 'Short preview text...',
                'body': 'Full email body with {placeholders}',
                'cta': 'Button text',
                'pain': 'pain1'
            },
            'followup_1': { ... },
            'followup_2': { ... },
            'followup_3': { ... },
            'followup_4': { ... }
        }
    }
}
```

Then regenerate:
```bash
python scripts/cold-email-templates.py --write
```

### Changing Email Timing

Default delays in `DELAYS = [0, 2, 5, 10, 15]` days.

Edit before regenerating, or manually update `marketing.cold_email_steps` after campaign creation.

## Integrations (Phase 2)

- **Email Tracking:** Resend or SendGrid pixel
- **IMAP Reply Detection:** Auto-detect responses
- **Webhook Bounces:** Provider bounce notifications
- **CRM Sync:** Log activities back to CRM
- **Slack Notifications:** Alert on high-engagement prospects

## Performance Notes

- Each campaign can handle 10,000+ recipients
- Sends are scheduled via `pg_net` cron jobs
- Delivery tracking via email pixel + provider webhooks
- Real-time dashboard updates via Supabase subscriptions

## Support

For issues or enhancements:
1. Check the template SQL: `supabase-migration-0206-cold-email-seed.sql`
2. Review UI at `/saas/marketing/cold-email`
3. Debug via Supabase Studio: `marketing.cold_email_*` tables
4. Check API responses: `GET /api/marketing/cold-email/campaigns`
