# Transaction Metering Implementation Guide

## Overview

This guide covers the complete setup of transaction-based metering for ErpJoy, including database setup, backend integration, frontend components, and email alerts.

**Key Features:**
- Tracks: Invoices, POS transactions, Payroll runs, Inventory receipts
- Plan limits: Free (1k/mo), Starter (50k/mo), Pro (500k/mo)
- Auto-upgrade triggers at 70%, 85%, 95%, and hard-block at 110%
- Expected conversion: 8-12% of active free users

## Setup Steps

### 1. Database Migration

The migration `8701_transaction_metering.sql` creates:
- `sysadmin.transaction_usage` table
- RPCs: `increment_transaction_count`, `get_transaction_status`, `get_transaction_history`

**Apply migration:**
```bash
# Using Supabase CLI
supabase migration up

# Or manually in Supabase dashboard
# Copy contents of supabase/migrations/8701_transaction_metering.sql into SQL editor
```

**Verify:**
```sql
-- Check table created
SELECT * FROM sysadmin.transaction_usage LIMIT 1;

-- Check plan limits updated
SELECT plan, max_transactions_per_month FROM sysadmin.plan_limits;
-- Expected:
-- free     | 1000
-- starter  | 50000
-- pro      | 500000
-- paid     | null (unlimited)
```

### 2. Backend Integration

#### A. Add Middleware to API Gateway

Edit `backend/services/api-gateway/server.js`:

```javascript
const { 
  createTransactionMeteringMiddleware, 
  transactionMeteringHeaders 
} = require('../../lib/transaction-metering');

// After auth middleware, add:

// Extract tenant from JWT token
app.use((req, res, next) => {
  const authHeader = req.headers.authorization;
  if (authHeader) {
    const token = authHeader.split(' ')[1];
    // Verify token and extract tenant_id
    const decoded = verifyJWT(token);
    if (decoded?.tenant_id) {
      req.tenantId = decoded.tenant_id;
      req.supabaseClient = supabaseFor(token);
    }
  }
  next();
});

// Apply transaction metering middleware
app.use((req, res, next) => {
  if (!req.tenantId || !req.supabaseClient) return next();
  
  const middleware = createTransactionMeteringMiddleware(
    req.supabaseClient,
    req.tenantId
  );
  middleware(req, res, next);
});

// Add response headers
app.use(transactionMeteringHeaders);
```

#### B. Environment Variables

Add to `.env` files:

```env
# Email alerts
SMTP_HOST=smtp.resend.com
SMTP_PORT=587
SMTP_USER=resend
SMTP_PASSWORD=your_resend_key
SMTP_FROM=noreply@erpjoy.com

# Supabase service role
SUPABASE_SERVICE_ROLE_KEY=your_service_role_key
```

#### C. Scheduler Setup

Add transaction alert cron job to Railway:

```
Port: 3005
Cron: "0 * * * *"  (every hour)
Command: node scheduler-service/transaction-alerts-cron.js
```

### 3. Frontend Integration

#### A. Add Alert Component

Add `TransactionCapAlert` component to dashboard header or main layout:

```typescript
import { TransactionCapAlert } from '@/components/billing/TransactionCapAlert';

export function DashboardLayout() {
  const [meter, setMeter] = useState(null);
  
  useEffect(() => {
    // Fetch transaction status
    supabaseClient.rpc('get_transaction_status', { p_tenant_id: tenantId })
      .then(({ data }) => setMeter(data));
  }, [tenantId]);

  return (
    <div>
      {meter && <TransactionCapAlert meter={meter} plan={meter.plan} />}
      {/* rest of dashboard */}
    </div>
  );
}
```

#### B. Add Analytics Dashboard

The page `/dashboard/analytics/transactions` is already created and displays:
- Current month usage
- Breakdown by transaction type
- 3-month history
- Export to CSV

#### C. Update Plan Selection

When showing the upgrade prompt (`/dashboard/billing/plans`), include parameter:

```
/dashboard/billing/plans?targetPlan=pro
```

### 4. Analytics & Tracking

Track conversion metrics using the analytics module:

```javascript
import { 
  trackCapAlertShown, 
  trackCapUpgradeClicked, 
  trackCapUpgradeCompleted 
} from '@/backend/lib/analytics-transaction-events';

// When alert is shown
await trackCapAlertShown(supabaseClient, tenantId, 95, 50000, 'urgent');

// When user clicks upgrade
await trackCapUpgradeClicked(supabaseClient, tenantId, 'transaction_alert');

// When upgrade completes
await trackCapUpgradeCompleted(supabaseClient, tenantId, 'free', 'pro');
```

## Monitored Routes

The following routes are automatically tracked:

```
POST /api/invoices              → invoice transaction
POST /api/pos/checkout          → pos transaction
POST /api/payroll/run           → payroll transaction
POST /api/inventory/receipt     → receipt transaction
```

To add more routes, update `TRANSACTION_TYPES` in `backend/lib/transaction-metering.js`.

## Response Headers

All responses include transaction usage headers:

```
X-Transactions-Used: 42000
X-Transactions-Limit: 50000
X-Transactions-Percent: 84.0
X-Transaction-Alert: You're at 84% of your monthly limit...
X-Transaction-Alert-Level: 85
```

## Email Alerts

Alerts are sent at 70%, 85%, 95%, and 110% usage thresholds.

**Email template includes:**
- Current usage vs limit
- Breakdown by transaction type
- Upgrade CTA button
- Link to analytics dashboard

**To test email:**

```bash
# In Supabase SQL editor
SELECT * FROM sysadmin.get_transaction_cap_alerts();

# View pending alerts and tenants that need emails
```

## Verification Checklist

- [ ] Migration 8701 applied to database
- [ ] `sysadmin.transaction_usage` table exists
- [ ] Plan limits updated: free=1000, starter=50000, pro=500000
- [ ] Middleware added to api-gateway/server.js
- [ ] Environment variables configured
- [ ] Frontend components imported
- [ ] Analytics page loads at /dashboard/analytics/transactions
- [ ] Email alerts configured and tested
- [ ] Scheduler cron job created
- [ ] Conversion metrics tracked

## Troubleshooting

### Transactions not being tracked

**Check:**
1. Is the middleware applied in api-gateway?
2. Are routes matching `TRANSACTION_TYPES`?
3. Are auth tokens being parsed correctly?
4. Are Supabase RPCs returning success?

```javascript
// Debug middleware
app.use((req, res, next) => {
  console.log(`Middleware: ${req.method} ${req.path}, tenantId: ${req.tenantId}`);
  next();
});
```

### Alerts not sending

**Check:**
1. SMTP credentials correct?
2. Email table has admin for tenant?
3. Cron job running?
4. Check scheduler logs

### High false positive rate

If too many low-usage alerts:
1. Adjust thresholds in `ALERT_THRESHOLDS` (70%, 85%, 95%)
2. Increase alert_sent_at debounce window
3. Check if activity is bursty

## Performance Considerations

- RPC calls are fast (<10ms) for queries under 100k transactions/month
- For very high-volume tenants, consider batch processing
- Logs: Check scheduler-service logs for alerting issues
- Database: `transaction_usage` table indexed on (tenant_id, year_month) for fast lookups

## Production Checklist

- [ ] Test with 1000+ transactions in a single month
- [ ] Verify hard-block at 110% prevents writes
- [ ] Confirm alert email delivery (check SMTP logs)
- [ ] Load test: 100 concurrent transactions
- [ ] Verify rollback plan if something breaks
- [ ] Monitor conversion metrics for first week
- [ ] Adjust thresholds based on user behavior

## Future Enhancements

1. **Dynamic limits**: Allow custom transaction caps per plan
2. **Burst allowance**: Temporary 20% burst window
3. **Carryover**: Unused transactions roll to next month
4. **Usage predictions**: Warn before hitting cap
5. **Custom alerts**: Let users set their own thresholds
6. **API quota headers**: Return remaining quota like GitHub
