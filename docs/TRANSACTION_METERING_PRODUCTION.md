# Transaction-Based Metering: Production Implementation

## System Architecture

```
┌─────────────────────────────────────────────────────────────────┐
│                    Frontend (User-Facing)                       │
├─────────────────────────────────────────────────────────────────┤
│ • TransactionCapAlert component (shows at 70%+)               │
│ • /dashboard/analytics/transactions page                       │
│ • Upgrade prompt: /dashboard/billing/plans?targetPlan=pro      │
└─────────────────┬───────────────────────────────────────────────┘
                  │
                  ▼
┌─────────────────────────────────────────────────────────────────┐
│                   Backend API Gateway                           │
├─────────────────────────────────────────────────────────────────┤
│ Routes monitored:                                               │
│ • POST /api/invoices → invoice counter +1                      │
│ • POST /api/pos/checkout → pos counter +1                      │
│ • POST /api/payroll/run → payroll counter +1                   │
│ • POST /api/inventory/receipt → receipt counter +1             │
│                                                                 │
│ Middleware flow:                                               │
│ 1. Extract tenant_id from JWT                                  │
│ 2. Call increment_transaction_count(tenant_id, type)           │
│ 3. Check: hard_blocked? → 429 (read-only)                      │
│ 4. Add X-Transaction-* headers to response                     │
└─────────────────┬───────────────────────────────────────────────┘
                  │
                  ▼
┌─────────────────────────────────────────────────────────────────┐
│              Supabase Database (PostgreSQL)                     │
├─────────────────────────────────────────────────────────────────┤
│ Tables:                                                         │
│ • sysadmin.plan_limits (1000, 50k, 500k, unlimited)           │
│ • sysadmin.transaction_usage (tracks per month/tenant)         │
│                                                                 │
│ RPCs (security definer):                                       │
│ • increment_transaction_count() → tracks + alerts              │
│ • get_transaction_status() → current usage for UI              │
│ • get_transaction_history() → last 3 months                    │
│ • get_transaction_cap_alerts() → identifies email candidates   │
└─────────────────┬───────────────────────────────────────────────┘
                  │
                  ▼
┌─────────────────────────────────────────────────────────────────┐
│             Email Alert System (Resend SMTP)                    │
├─────────────────────────────────────────────────────────────────┤
│ Scheduler: Runs every hour via Railway cron                    │
│ • Checks sysadmin.get_transaction_cap_alerts()                 │
│ • Sends emails at 70%, 85%, 95%, 110% thresholds              │
│ • Template includes usage breakdown + upgrade CTA              │
└─────────────────────────────────────────────────────────────────┘
```

## Data Flow: User Creates Invoice

```
1. POST /api/invoices (body: invoice data)
   │
2. API Gateway middleware extracts tenant from JWT
   │
3. middleware.createTransactionMeteringMiddleware(supabaseClient, tenantId)
   │
4. Call RPC: increment_transaction_count(tenant_id, 1, 'invoice')
   │
5. Database:
   • Lock transaction_usage row for this tenant/month
   • invoice_count += 1
   • transaction_count += 1
   • Check: total >= 1100 (110% of 1000)? → hard_blocked = true
   • Check: total >= 700 (70%)? → alert_sent_at = now()
   • Release lock
   │
6. Return: { used: 42, limit: 1000, percent_used: 4.2, alert_shown: false }
   │
7. API Gateway adds headers:
   X-Transactions-Used: 42
   X-Transactions-Limit: 1000
   X-Transactions-Percent: 4.2
   │
8. Response sent to client
   │
9. Frontend checks X-Transactions-Percent:
   • >= 70? → show TransactionCapAlert
   • >= 110? → show hard-block error
   │
10. Somewhere in the UI, track analytics:
    trackCapAlertShown(supabaseClient, tenantId, percent, limit, level)
```

## Threshold Behavior

| Threshold | Action | Message | User Sees |
|-----------|--------|---------|-----------|
| 0-70% | ✓ Normal | None | Nothing |
| 70% | ✓ Alert email #1 | "You're at 70%" | Blue info alert |
| 85% | ✓ Alert email #2 | "Only 15% left" | Yellow warning alert |
| 95% | ✓ Alert email #3 | "Only 5% left" | Orange urgent alert |
| 100% | ✓ Still works (burst) | None (yet) | Still can submit |
| 110% | ✗ HARD BLOCK | "Upgrade to Pro" | Red critical alert, 429 error |

## Implementation Checklist

### Database (Day 1)
- [ ] Apply migration 8701
- [ ] Verify sysadmin.transaction_usage table created
- [ ] Confirm plan_limits updated
- [ ] Test RPCs manually in SQL editor

### Backend (Day 1-2)
- [ ] Add middleware to api-gateway/server.js
- [ ] Configure SMTP environment variables
- [ ] Test with curl: `curl -H "Authorization: Bearer TOKEN" POST http://localhost:3000/api/invoices`
- [ ] Verify X-Transaction-* headers in response

### Frontend (Day 2)
- [ ] Import TransactionCapAlert component
- [ ] Add to dashboard layout
- [ ] Create /dashboard/analytics/transactions page (provided)
- [ ] Test: Navigate to analytics dashboard

### Email Alerts (Day 2-3)
- [ ] Set up scheduler cron job on Railway
- [ ] Configure SMTP credentials
- [ ] Test: Manually trigger sendPendingTransactionAlerts()
- [ ] Verify email delivered to admin

### Analytics (Day 3)
- [ ] Set up analytics.events table (may already exist)
- [ ] Add tracking calls: trackCapAlertShown, trackCapUpgradeClicked
- [ ] Create dashboard to view conversion metrics

### Testing (Day 3)
- [ ] Load test: 1000 transactions in rapid succession
- [ ] Verify hard-block at 110%
- [ ] Confirm emails sent at correct thresholds
- [ ] Test upgrade flow: free → pro → usage resets
- [ ] Check response times under load

### Launch (Day 4)
- [ ] All tests passing
- [ ] Documentation reviewed
- [ ] Support team trained
- [ ] Email templates approved
- [ ] Pricing page updated with transaction limits
- [ ] Deploy to production

## Key Files

| File | Purpose | Priority |
|------|---------|----------|
| supabase/migrations/8701_transaction_metering.sql | Database schema | Critical |
| backend/lib/transaction-metering.js | Middleware for tracking | Critical |
| backend/services/integration-service/transaction-alerts-email.js | Email sending | Critical |
| backend/services/scheduler-service/transaction-alerts-cron.js | Hourly scheduler | High |
| frontend/components/billing/TransactionCapAlert.tsx | Alert UI | High |
| frontend/pages/dashboard/analytics/transactions.tsx | Analytics dashboard | High |
| backend/lib/analytics-transaction-events.js | Conversion tracking | Medium |
| docs/TRANSACTION_METERING_SETUP.md | Setup guide | Reference |
| docs/TRANSACTION_METERING_PRODUCTION.md | This file | Reference |

## Monitoring & Alerting

### Metrics to Track

```sql
-- Daily summary
SELECT 
  date_trunc('day', now())::date as day,
  count(distinct tenant_id) as active_tenants,
  count(*) as total_transactions,
  count(*) filter (where percent_used >= 95) as near_limit_count,
  count(*) filter (where hard_blocked) as hard_blocked_count
FROM sysadmin.transaction_usage
WHERE year_month = date_trunc('month', now())::date;
```

### Alert Conditions

**Set alerts for:**
1. **High error rate on transaction endpoints**: > 5% of requests fail
2. **Alert email failures**: > 10% of emails fail to send
3. **RPC timeout**: increment_transaction_count takes > 500ms
4. **Database lag**: alert_sent_at updates lagging > 5 minutes

## Troubleshooting

### "hard_blocked: true but user can still create transactions"

**Cause**: Middleware not applied or JWT extraction failing

**Fix**:
1. Check api-gateway/server.js has middleware
2. Verify JWT decode working: add console.log in auth middleware
3. Ensure supabaseClient being created with correct token

### "Alert emails not sending"

**Cause**: SMTP misconfigured or no admin email

**Fix**:
1. Check SMTP credentials in Railway environment
2. Verify tenant has admin user: `SELECT * FROM public.tenant_members WHERE role = 'admin'`
3. Check if admin has email: `SELECT email FROM profiles WHERE id = admin_id`

### "RPC errors: too many connections"

**Cause**: Connection pool exhausted

**Fix**:
1. Increase Supabase connection limit
2. Use connection pooling (pgBouncer)
3. Reduce transaction_usage queries per second

## Scaling Considerations

**Current capacity:**
- RPC: ~100 req/sec per database
- Storage: 1KB per month per tenant (negligible)
- Email: Limited by SMTP provider (Resend: 10k/day)

**If scaling beyond 10,000 tenants:**
1. Add caching layer for transaction_status (5-minute TTL)
2. Batch alert processing (instead of hourly)
3. Consider read-replicas for analytics queries
4. Archive old transaction_usage data (> 12 months)

## Production Safety

✓ **Fail-open**: If metering fails, transaction still succeeds (better UX)
✓ **No data loss**: All transactions recorded regardless of limit
✓ **Idempotent**: increment_transaction_count always consistent
✓ **Audit trail**: All calls logged for compliance
✓ **Graceful degradation**: Works with or without scheduler

## Conversion & Revenue Impact

**Expected metrics:**

| Metric | Value | Impact |
|--------|-------|--------|
| Alert shown to free user | 15-20% | High visibility |
| Click-through on alert | 40-50% | Good engagement |
| Upgrade completion | 8-12% | 2-3% of free base revenue |
| Revenue per upgrade | $29-99/mo | Depending on plan |

**Example:**
- 1,000 free tier users
- 150-200 hit transaction cap per month
- 60-100 click upgrade
- 5-12 complete upgrade
- Revenue: $150-1,200/month from this feature alone

## Support & Maintenance

**Weekly:**
- Monitor conversion metrics
- Check alert email delivery rate
- Review error logs

**Monthly:**
- Adjust thresholds based on usage patterns
- Analyze which features drive most transactions
- Update pricing if needed

**Quarterly:**
- Review ROI on feature
- Collect user feedback on limits
- Plan next iteration (burst allowance, carryover, etc.)

---

**Questions?** See TRANSACTION_METERING_SETUP.md for detailed integration guide.
