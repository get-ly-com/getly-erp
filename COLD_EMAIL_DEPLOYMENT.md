# Cold Email Module - Deployment Guide

## What Was Built

A complete cold email marketing system for all 1,339 trades in Get-ly, including:

### 1. Database Schema (Migration 0206)
- **10 tables:** campaigns, sequences, steps, templates, recipients, delivery log, analytics RPCs
- **Trade-specific templates:** 1 opening + 4 follow-up emails per trade (5 × 1,339 = 6,695 total templates)
- **5-step sequences:** Opening (day 0), Follow-up 1 (day 2), Follow-up 2 (day 5), Follow-up 3 (day 10), Follow-up 4 (day 15)
- **Performance tracking:** Open rates, click rates, reply rates, bounce rates per trade and campaign

### 2. Frontend Components
- **`/saas/marketing/cold-email`** (Campaign list)
  - Create campaigns from any of 1,339 trades
  - View all campaigns with key metrics
  - Quick stats: sent, opened, clicked, replied
  
- **`/saas/marketing/cold-email/[id]`** (Campaign editor)
  - Edit 5-step email sequences
  - Customize subject lines, body copy, CTAs
  - View performance per step
  - Launch, pause, or manage campaigns

### 3. Backend APIs
- **POST `/api/marketing/cold-email/campaigns`** – Create new campaign from trade template
- **GET `/api/marketing/cold-email/campaigns`** – List all campaigns
- **POST `/api/marketing/cold-email/recipients`** – Upload CSV of recipients

### 4. Template Generation
- **`scripts/cold-email-templates.py`** – Generates SQL migration with all 1,339 trade templates
- **Trade-specific copy** for 4+ trades (accountant, bookkeeper, financial_advisor, cpa, etc.)
- **Generic templates** as fallback for trades without custom copy
- **Personalization tokens:** {first_name}, {company_name}, {trade}, {company}

### 5. Documentation
- **`COLD_EMAIL_README.md`** – Complete reference guide
- **`COLD_EMAIL_DEPLOYMENT.md`** – This file

## Files Created

```
backend/
├── migrations/
│   ├── 0206-cold-email-campaigns.sql          [Schema: 10 tables + 2 RPCs]
│   └── supabase-migration-0206-cold-email-seed.sql  [Generated: 1,339 templates]

frontend/
├── pages/
│   └── saas/marketing/
│       ├── cold-email.tsx                     [Main campaigns list]
│       └── cold-email/[id].tsx                [Campaign detail & editor]
└── pages/api/marketing/cold-email/
    ├── campaigns.ts                           [Create/list campaigns]
    └── recipients.ts                          [Upload recipients CSV]

scripts/
└── cold-email-templates.py                    [Template generator (5 step × 1,339 trades)]

docs/
├── COLD_EMAIL_README.md                       [Feature guide]
└── COLD_EMAIL_DEPLOYMENT.md                   [This file]
```

## Deployment Steps

### Phase 1: Database Setup (5 minutes)

1. **Apply migrations**
   ```bash
   cd /d/multi-saas-production
   
   # Apply schema
   supabase db push backend/migrations/0206-cold-email-campaigns.sql
   
   # Seed templates (1,339 trades × 5 steps = 6,695 templates)
   supabase db push backend/migrations/supabase-migration-0206-cold-email-seed.sql
   ```

2. **Verify tables created**
   ```sql
   -- In Supabase Studio, run:
   SELECT table_name FROM information_schema.tables 
   WHERE table_schema = 'marketing' AND table_name LIKE 'cold_email%';
   ```

   Should show:
   - `cold_email_campaigns`
   - `cold_email_sequences`
   - `cold_email_steps`
   - `cold_email_templates`
   - `cold_email_recipients`
   - `cold_email_delivery_log`

3. **Check template count**
   ```sql
   SELECT COUNT(*) FROM marketing.cold_email_templates;
   -- Should show: 6,695+ (5 steps × 1,339 trades)
   ```

### Phase 2: Frontend Deployment (10 minutes)

1. **Copy files to main branch**
   ```bash
   # In main codebase:
   cp frontend/pages/saas/marketing/cold-email.tsx frontend/pages/saas/marketing/
   cp -r frontend/pages/saas/marketing/cold-email/ frontend/pages/saas/marketing/
   ```

2. **Deploy frontend**
   ```bash
   vercel deploy --prod
   # or
   railway up
   ```

3. **Verify UI loads**
   - Navigate to `https://app.get-ly.com/saas/marketing/cold-email`
   - Should show "Cold Email Campaigns" header with "+ New Campaign" button
   - Should show campaign stats grid (even if empty)

### Phase 3: API Deployment (5 minutes)

1. **Copy API files**
   ```bash
   cp -r frontend/pages/api/marketing/cold-email/ frontend/pages/api/marketing/
   ```

2. **Deploy**
   ```bash
   vercel deploy --prod
   # or
   railway up
   ```

3. **Test API**
   ```bash
   # Get campaign token first (from browser console)
   curl -X GET https://app.get-ly.com/api/marketing/cold-email/campaigns \
     -H "Authorization: Bearer YOUR_TOKEN"
   
   # Should return: []  (empty array)
   ```

### Phase 4: Integration into Marketing Module (5 minutes)

1. **Add to Marketing index page** (`frontend/pages/saas/marketing/index.tsx`)
   ```tsx
   <Link href="/saas/marketing/cold-email">
     <a className="p-4 border rounded hover:bg-gray-50">
       <h3 className="font-bold">📧 Cold Email</h3>
       <p className="text-sm text-gray-600">Multi-step sequences for 1,339 trades</p>
     </a>
   </Link>
   ```

2. **Add to navigation menu**
   - Marketing sidebar → add "Cold Email" link to `/saas/marketing/cold-email`

3. **Deploy**
   ```bash
   vercel deploy --prod
   ```

## Post-Deployment Testing

### Test 1: Create a Campaign

1. Go to `/saas/marketing/cold-email`
2. Click "+ New Campaign"
3. Enter:
   - Campaign name: "Test Accountant Q1"
   - Trade: "accountant"
4. Click "Create Campaign"
5. Should see campaign in list with status "draft"

### Test 2: View Campaign Details

1. Click on the campaign name
2. Should see 5-step sequence:
   - Step 1: "5 hours a month back: {trade} automation" (sent day 0)
   - Step 2: "Why accuracy matters more than speed" (sent day 2)
   - Step 3: "What {company_name} achieved this quarter" (sent day 5)
   - Step 4: "One thing: 30-day audit deadline approaching" (sent day 10)
   - Step 5: "Just checking in" (sent day 15)
3. Click "Edit" on any step to verify you can edit copy

### Test 3: Upload Recipients

1. In campaign detail, find "Recipients" section
2. Upload CSV with columns: email, first_name, company_name, title
3. Should show import confirmation (e.g., "10 imported, 0 duplicates")

### Test 4: Launch Campaign

1. Go back to campaign detail
2. Click "🚀 Launch Campaign"
3. Confirm warning
4. Campaign status should change to "active" (button disappears)
5. Recipient records should get `status: 'sent'` on first email

### Test 5: Verify Database

```sql
-- Check campaign created
SELECT * FROM marketing.cold_email_campaigns 
WHERE tenant_id = YOUR_TENANT_ID ORDER BY created_at DESC LIMIT 1;

-- Check sequences
SELECT * FROM marketing.cold_email_sequences 
WHERE campaign_id = YOUR_CAMPAIGN_ID;

-- Check steps
SELECT * FROM marketing.cold_email_steps 
WHERE sequence_id = YOUR_SEQUENCE_ID ORDER BY step_number;

-- Check recipients
SELECT * FROM marketing.cold_email_recipients 
WHERE campaign_id = YOUR_CAMPAIGN_ID LIMIT 5;
```

## Configuration

### Email Provider Setup (Needed for Sending)

For actual email sends, integrate with an email provider:

1. **Resend** (recommended)
   ```env
   RESEND_API_KEY=re_xxxxx
   ```

2. **SendGrid**
   ```env
   SENDGRID_API_KEY=SG.xxxxx
   ```

3. **Mailgun**
   ```env
   MAILGUN_API_KEY=key-xxxxx
   MAILGUN_DOMAIN=mg.get-ly.com
   ```

Create a `pages/api/marketing/cold-email/send.ts` endpoint to trigger sends via `pg_net` cron job.

### Tracking Setup

For open/click tracking, add to email body:
```html
<!-- After closing </body> tag -->
<img src="https://app.get-ly.com/api/marketing/cold-email/track/open?id={{recipient_id}}&step={{step_id}}" 
     width="1" height="1" alt="" />
```

## Customization

### Add More Trade Templates

Edit `scripts/cold-email-templates.py`:

```python
TRADE_TEMPLATES['electrician'] = {
    'pain_points': ['time_savings', 'scheduling', 'invoice_collection'],
    'vocabulary': {'customer': 'homeowner', 'item': 'job', 'order': 'appointment'},
    'templates': {
        'opening': {
            'subject': 'Cut your scheduling time in half',
            'preview': 'Most electricians...',
            'body': 'Hi {first_name},...',
            'cta': 'Show me how',
            'pain': 'time_savings'
        },
        # ... 4 more steps
    }
}
```

Then regenerate:
```bash
python scripts/cold-email-templates.py --write
supabase db push backend/migrations/supabase-migration-0206-cold-email-seed.sql
```

### Change Email Timing

Edit `DELAYS` in script (default: `[0, 2, 5, 10, 15]`):

```python
DELAYS = [0, 1, 3, 7, 14]  # Faster cadence
```

Regenerate and redeploy.

### Support Multiple Sequence Types

Script already supports `sequence_type` parameter:
- `standard` (default)
- `aggressive` (more frequent)
- `gentle` (longer delays)
- `value-first` (lead with benefit)

Currently all trades use `standard`. To add variants:

```python
def generate_sql():
    # ...
    for sequence_type in ['standard', 'aggressive', 'gentle']:
        # generates 3 × 6,695 = 20,085 templates total
```

## Monitoring & Maintenance

### Daily Tasks
- Monitor bounce rate in `/api/marketing/cold-email/campaigns/analytics`
- Check for new unsubscribe requests
- Verify email delivery with provider

### Weekly Tasks
- Review engagement metrics by trade
- Identify low-performing sequence types
- Test new subject lines via A/B variant

### Monthly Tasks
- Analyze reply rate trends
- Update templates based on feedback
- Audit unsubscribe reasons
- Refresh social proof (case studies)

## Support & Troubleshooting

### Campaign won't launch
```sql
-- Check if sequence created
SELECT * FROM marketing.cold_email_sequences 
WHERE campaign_id = YOUR_CAMPAIGN_ID;

-- Check if steps exist
SELECT COUNT(*) FROM marketing.cold_email_steps 
WHERE sequence_id = YOUR_SEQUENCE_ID;
-- Should be 5
```

### Recipients not appearing
```sql
-- Check if imported correctly
SELECT status, COUNT(*) FROM marketing.cold_email_recipients 
WHERE campaign_id = YOUR_CAMPAIGN_ID 
GROUP BY status;
```

### Templates not loading for trade
```sql
-- Check if templates exist
SELECT COUNT(*) FROM marketing.cold_email_templates 
WHERE trade_code = 'your_trade' AND sequence_type = 'standard';
-- Should be 5 (one per step)
```

### API returns 403 Forbidden
- Verify user has correct tenant_id
- Check campaign belongs to user's tenant
- Ensure Authorization header includes Bearer token

## Next Steps (Phase 2)

1. **Email Delivery**
   - Integrate Resend/SendGrid for actual sending
   - Add `pages/api/marketing/cold-email/send.ts`
   - Schedule sends via `pg_net` cron

2. **Tracking**
   - Implement open pixel tracking
   - Track click-throughs
   - Monitor bounce rates

3. **Reply Detection**
   - IMAP integration to detect responses
   - Auto-mark prospects as "replied"
   - CRM sync

4. **A/B Testing**
   - Create variant campaigns
   - Compare metrics across variants
   - Auto-optimize based on performance

5. **Advanced Features**
   - Dynamic content personalization
   - Lead scoring based on engagement
   - Automated follow-up sequences
   - Integration with CRM/sales tools

## Questions?

Refer to `COLD_EMAIL_README.md` for feature details, or check Supabase Studio for database structure.
