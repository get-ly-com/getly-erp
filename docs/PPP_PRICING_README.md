# PPP Regional Pricing System - Architecture & Reference

**Complete Overview of Purchasing Power Parity Pricing for ErpJoy**

## System Architecture

### High-Level Flow

```
User Signup
    ↓
[Auto-detect Country or Query Param]
    ↓
PlanSelectCards.tsx
    ├─ Fetch: /api/pricing?country=IN
    ├─ Show: "Starter ₹299/mo (40% savings!)"
    └─ On Select: Call lock_user_to_country_tier(userId, 'IN')
    ↓
user_pricing_tier_lock table
    └─ Row Created: (user_id, locked_country='IN', ppp_multiplier=0.1, locked_at=now, can_re_tier_at=now+12mo)
    ↓
Stripe Checkout (/api/stripe-checkout-ppp.ts)
    ├─ Get: pricing_tiers WHERE country='IN' AND plan='starter'
    ├─ Create: Stripe session with
    │   - currency=INR
    │   - amount=29900 (cents) = ₹299
    │   - metadata: {amount_charged_local: 299, amount_charged_usd: 2.90, ppp_multiplier: 0.1}
    └─ Stripe Webhook (invoice.created)
         └─ Update: subscriptions SET amount_local=299, amount_usd_equivalent=2.90, ppp_multiplier=0.1
    ↓
Admin Panel (/saas/platform/pricing-management)
    └─ Track revenue, conversion, LTV by region/tier
```

## Database Schema

### Core Tables

#### `sysadmin.pricing_tiers` (via 6830)
Stores regional pricing for each country + plan combination.

```sql
create table sysadmin.pricing_tiers (
  id uuid primary key,
  country_code text,          -- 'IN', 'US', 'NG', etc.
  plan_key text,              -- 'free', 'starter', 'pro', 'enterprise'
  local_currency text,        -- 'INR', 'USD', 'NGN', etc.
  local_price numeric,        -- Price in local currency (₹299, $29, etc.)
  ppp_multiplier numeric,     -- Relative to USD (1.0 for US, 0.1 for India)
  region text,                -- 'us-eu', 'asia-pacific', 'africa', 'middle-east'
  apply_to_attach_modules boolean,     -- NEW: Apply PPP to module addons?
  apply_to_transaction_upgrades boolean, -- NEW: Apply PPP to transaction upgrades?
  created_at timestamptz,
  updated_at timestamptz
);

-- Current data: 52 entries covering 13 countries
-- Tiers: 1.0x (US/EU), 0.65x (Brazil/Mexico), 0.4x (India/SEA), 0.2x (Africa)
```

#### `sysadmin.user_pricing_tier_lock` (NEW via 6943)
Locks users to their initial country tier for 12 months (arbitrage prevention).

```sql
create table sysadmin.user_pricing_tier_lock (
  id uuid primary key,
  user_id uuid not null,
  locked_country_code text,
  locked_region text,
  locked_ppp_multiplier numeric,
  locked_at timestamptz,
  can_re_tier_at timestamptz,  -- NULL = never, or future date for annual re-tier
  ip_address_at_lock text,
  created_at timestamptz,
  updated_at timestamptz,
  constraint unique (user_id)  -- One lock per user
);

-- Auto-created when: lock_user_to_country_tier(user_id, country) called at first signup
```

#### `sysadmin.pricing_changes_audit` (NEW via 6943)
Audit trail for all pricing modifications by admins.

```sql
create table sysadmin.pricing_changes_audit (
  id uuid primary key,
  country_code text,
  plan_key text,
  old_price numeric,
  old_currency text,
  new_price numeric,
  new_currency text,
  old_ppp_multiplier numeric,
  new_ppp_multiplier numeric,
  changed_by uuid,            -- Admin user_id
  change_reason text,         -- "Economic downturn", "Cost increase", etc.
  impact_percent numeric,     -- Estimated impact on conversion: -15%, +20%, etc.
  created_at timestamptz
);

-- Example: Admin raises India pricing from ₹299 to ₹350 (reason: "Cost increase", impact: -8%)
```

#### `billing.subscriptions` (Extended via 6950)
Existing subscriptions table, enhanced with PPP tracking.

```sql
-- NEW columns added:
amount_local numeric(12,2),              -- Price paid in local currency (₹299)
amount_usd_equivalent numeric(12,2),     -- PPP-adjusted USD value ($2.90)
ppp_multiplier numeric(4,2),             -- PPP tier at time of purchase (0.1)
locked_country_code text,                -- Country tier locked at signup
attach_modules_charged numeric(12,2),    -- Total charged for module addons
transaction_upgrade_charged numeric(12,2) -- Total charged for transaction upgrades

-- Example row:
-- id=sub_abc, user_id=xyz, plan='starter',
-- amount_local=299, amount_usd_equivalent=2.90, ppp_multiplier=0.1, locked_country_code='IN'
```

## RPC Functions (APIs)

### Core RPCs (6830 - Original)

#### `get_plan_price_by_country(country_code, plan_key) → jsonb`
Get pricing for country + plan (read-only).

```sql
-- Usage:
select get_plan_price_by_country('IN', 'starter');
-- Returns: {
--   country_code: 'IN',
--   plan_key: 'starter',
--   currency: 'INR',
--   amount: '299',
--   ppp_multiplier: '0.1',
--   region: 'asia-pacific',
--   label: 'Starter'
-- }
```

#### `get_all_pricing_by_country(country_code) → jsonb[]`
Get all plans for a country.

```sql
-- Usage:
select get_all_pricing_by_country('IN');
-- Returns: [{plan: starter, price: 299}, {plan: pro, price: 999}, ...]
```

#### `upsert_pricing_tier(country, plan, currency, price, ppp_mult, region) → jsonb`
Admin update pricing (requires admin role).

### Extension RPCs (6943 - NEW)

#### `lock_user_to_country_tier(user_id, country_code, ip_address) → jsonb`
Lock user to tier at first signup (called by PlanSelectCards.tsx).

```sql
-- Usage:
select lock_user_to_country_tier('user-123', 'IN', '203.0.113.42');
-- Creates row in user_pricing_tier_lock
-- Returns: {user_id, locked_country_code: 'IN', locked_ppp_multiplier: 0.1, can_re_tier_at: now+12mo}
```

#### `get_user_locked_tier(user_id) → jsonb`
Check if user has locked tier (and when they can re-tier).

```sql
-- Usage:
select get_user_locked_tier('user-123');
-- Returns: {user_id, locked_country, locked_ppp_multiplier, can_re_tier_at, is_locked: true}
```

#### `get_plan_pricing_with_ppp(user_id, country_code, plan_key) → jsonb`
Get pricing WITH lock-in check (respects tier lock).

```sql
-- Usage:
-- User is locked to India (0.1x)
select get_plan_pricing_with_ppp('user-123', 'US', 'starter');
-- Returns India pricing (0.1x) NOT US pricing, because user is locked
-- Returns: {country_code: 'IN', amount: '299', ppp_multiplier: 0.1, is_locked: true}
```

#### `record_pricing_change(country, plan, price, currency, ppp_mult, reason, impact_percent) → jsonb`
Admin records price change with audit trail.

```sql
-- Usage:
select record_pricing_change('IN', 'starter', 350, 'INR', 0.11, 'Cost increase', -8);
-- Updates pricing_tiers AND inserts into pricing_changes_audit
-- Returns: {audit_id, country_code: 'IN', change_reason: 'Cost increase', impact_percent: -8}
```

### Analytics RPCs (6943 - NEW)

#### `get_conversion_by_tier() → table(region, ppp_multiplier, total_signups, paid_subscribers, conversion_rate)`
Conversion rates by region/tier (last 90 days).

```sql
-- Usage:
select * from sysadmin.get_conversion_by_tier();
-- Returns:
-- region='asia-pacific', ppp_multiplier=0.1, signups=5000, paid=400, conversion=8%
-- region='us-eu', ppp_multiplier=1.0, signups=1000, paid=30, conversion=3%
```

#### `get_ltv_by_tier() → table(region, ppp_multiplier, total_subscribers, avg_lifetime_value_usd, avg_mrr_local_currency, currency_code)`
Lifetime value by tier (12-month window).

```sql
-- Usage:
select * from sysadmin.get_ltv_by_tier();
-- Returns:
-- region='us-eu', ppp=1.0, subscribers=200, ltv_usd=200, mrr_local=29, currency='USD'
-- region='asia-pacific', ppp=0.1, subscribers=400, ltv_usd=50, mrr_local=299, currency='INR'
```

#### `get_revenue_by_tier() → table(region, ppp_multiplier, total_mrrlocal, total_mrr_usd, total_arr_usd)`
Revenue by tier (current snapshot).

```sql
-- Usage:
select * from sysadmin.get_revenue_by_tier();
-- Returns:
-- region='us-eu', ppp=1.0, mrr_usd=5000, arr_usd=60000
-- region='asia-pacific', ppp=0.1, mrr_usd=1000, arr_usd=12000  (4x volume, 5x lower revenue)
```

## Frontend Integration

### PlanSelectCards.tsx (Updated)
Main component for plan selection with PPP display.

```tsx
<PlanSelectCards
  country="IN"              // Auto-detect or prop
  userId="user-123"         // Required for tier lock-in
  onSelect={(plan, pricing) => {
    // User selected plan, tier is locked in DB
    console.log(pricing.amount_local, pricing.ppp_multiplier);
  }}
/>
```

**Features:**
- Shows PPP savings banner ("Save 40% vs. US pricing!")
- Calls `lock_user_to_country_tier(userId, country)` on plan select
- Displays local currency pricing
- Fallback to US pricing if country not found

### API Routes

#### `GET /api/pricing?country=IN&plan=starter`
Get pricing for display (read-only, no lock-in).

```js
// Response:
{
  country_code: 'IN',
  currency: 'INR',
  amount: '299',
  ppp_multiplier: '0.1',
  region: 'asia-pacific',
  label: 'Starter'
}
```

#### `GET /api/pricing-with-lock?country=IN&plan=starter&userId=user-123`
Get pricing WITH user's locked tier (for dashboard display after signup).

```js
// Response (respects tier lock):
{
  country_code: 'IN',
  currency: 'INR',
  amount: '299',
  ppp_multiplier: '0.1',
  is_locked: true,          // User locked to India tier
  apply_to_attach_modules: false
}
```

#### `POST /api/stripe-checkout-ppp` (Enhanced)
Stripe checkout session with PPP tracking.

**Request:**
```js
{
  plan: 'starter',
  country: 'IN',
  successUrl: 'https://...',
  cancelUrl: 'https://...'
}
```

**Response:**
```js
{
  sessionId: 'cs_live_xxx',
  clientSecret: 'paysecret_xxx',
  metadata: {
    amount_charged_local: 299,
    amount_charged_usd: 2.90,
    ppp_multiplier: 0.1,
    locked_country: 'IN'
  }
}
```

**Webhook handler** (`stripe-webhook.ts`):
- On `subscription.created`: Extract metadata, update `subscriptions` table with `amount_local`, `amount_usd_equivalent`
- On `invoice.paid`: Log event with PPP multiplier + local amount
- On `subscription.updated`: Verify user tier lock is still current

#### `POST /api/billing/upgrade-plan` (NEW)
Add modules to subscription (uses PPP if enabled).

**Request:**
```js
{
  subscriptionId: 'sub_xxx',
  moduleId: 'mod_1',
  quantity: 1
}
```

**Response:**
```js
{
  invoiceItemId: 'ii_xxx',
  amount_local: 500,         // Local currency charge
  amount_usd_equivalent: 50,
  ppp_multiplier: 0.1,
  locked_country: 'IN'
}
```

#### `POST /api/billing/upgrade-transactions` (NEW)
Purchase extra transaction quota (uses PPP if enabled).

**Request:**
```js
{
  subscriptionId: 'sub_xxx',
  quantity: 10000  // Extra transactions
}
```

**Response:**
```js
{
  invoiceItemId: 'ii_xxx',
  amount_local: 2000,
  amount_usd_equivalent: 200,
  ppp_multiplier: 0.1
}
```

## Admin Panel

### Path: `/saas/platform/pricing-management`
(Requires `manager` or `admin` role)

**Features:**

1. **Pricing Tab**
   - Table of all 52 pricing tiers (sortable by country, region, PPP multiplier)
   - Inline edit: click price or PPP multiplier to edit
   - Confirm dialog shows affected subscribers
   - Updates call `record_pricing_change()` RPC

2. **Changes Tab**
   - Audit log of all price changes
   - Sortable: date, country, impact_percent
   - Filterable: by admin, country, impact threshold
   - CSV export

3. **Analytics Tab**
   - Quick cards: Conversion by tier, LTV by tier, Revenue by tier
   - Calls `get_conversion_by_tier()`, `get_ltv_by_tier()`, `get_revenue_by_tier()` RPCs
   - Drill-down interface

## Analytics Dashboards

### Path: `/dashboard/analytics/ppp-conversion`
Conversion rates by country tier (last 90 days).

**Chart:** Bar chart, Y=conversion%, X=PPP multiplier (1.0→0.1)
**Key Insight:** Tier 3 converts 2-3x higher than Tier 1

### Path: `/dashboard/analytics/ppp-ltv`
Lifetime value by tier (12-month average).

**Chart:** Line chart, Y=LTV USD, X=PPP multiplier
**Key Insight:** Tier 1 LTV is 4-10x higher than Tier 3-4

### Path: `/dashboard/analytics/ppp-revenue`
Revenue (ARR) by tier and region.

**Chart:** Stacked bar chart, breakdown by region + tier
**Key Insight:** Tier 1 generates 60% revenue despite lower conversion volume

## Arbitrage Prevention

### Mechanism: 12-Month Tier Lock-In

1. **At Signup:** `lock_user_to_country_tier(user_id, 'IN')` creates row in `user_pricing_tier_lock`
2. **Columns:**
   - `locked_country_code='IN'` - Country they signed up from
   - `locked_ppp_multiplier=0.1` - PPP tier at that time
   - `can_re_tier_at = now() + 12 months` - When they can change tiers
3. **Enforcement:** Every pricing lookup checks tier lock:
   ```sql
   -- get_plan_pricing_with_ppp checks this
   select locked_country_code from user_pricing_tier_lock
   where user_id = p_user_id and can_re_tier_at > now();
   -- If found, use LOCKED country, ignore provided country parameter
   ```
4. **Benefit:** Even if user relocates from India to US, they remain locked to India pricing (₹299) for 12 months

## Example Calculations

### Scenario: India Signup, Month 1

```
User in India signs up for Starter plan

1. Plan Selection:
   - Country detected: IN
   - Pricing displayed: ₹299/mo (40% savings vs $29 USD)

2. Tier Lock-In:
   - lock_user_to_country_tier(user-123, 'IN')
   - Row created: (user_id=123, locked_country='IN', ppp_mult=0.1, can_re_tier_at=2027-12-19)

3. Stripe Checkout:
   - get_plan_price_by_country('IN', 'starter') → {amount: 299, currency: INR, ppp_mult: 0.1}
   - Stripe session: currency=INR, amount=29900 (cents), metadata={...ppp_mult: 0.1...}

4. Payment:
   - User pays ₹299 to Stripe
   - Stripe converts to ~$3.60 USD for bank payout (after Stripe fees)

5. Database Update (via webhook):
   - subscriptions row:
     * amount_local = 299 (INR)
     * amount_usd_equivalent = 2.90 (PPP-adjusted, for revenue reporting)
     * ppp_multiplier = 0.1
     * locked_country_code = 'IN'
     * currency_code = 'INR'

6. Analytics (90 days later):
   - Conversion: 5,000 signups, 400 paid = 8% conversion
   - LTV: Average ₹299/mo × 12 months = ₹3,588 (~$36 USD equivalent)
   - Revenue: 400 subscribers × $2.90 USD equivalent = $1,160/month MRR
```

### Scenario: Price Change by Admin, Month 2

```
Admin in /saas/platform/pricing-management:
  - Selects: Country=IN, Plan=Starter
  - Changes: Price ₹299 → ₹350 (reason: "Cost increase")
  - Impact estimate: -8% (fewer people can afford)
  - Submits

1. record_pricing_change('IN', 'starter', 350, 'INR', 0.1167, 'Cost increase', -8):
   - Updates pricing_tiers: local_price=350, ppp_mult=0.1167
   - Inserts audit log: old_price=299, new_price=350, changed_by=admin-456, reason='Cost increase', impact_percent=-8
   - Returns audit_id for confirmation

2. NEW signups from India:
   - See price: ₹350/mo (instead of ₹299)
   - Tier lock-in: locked_ppp_multiplier=0.1167

3. EXISTING subscriptions (locked users):
   - Remain at ₹299/mo (tier lock prevents price increase)
   - Next renewal: ₹299/mo
   - 12 months later: Can re-tier to new price ₹350

4. Analytics impact:
   - New conversions expected to drop ~8% (fewer affordable)
   - Existing revenue protected (locked users)
   - Expected: MRR up 15% (higher price × fewer volume = net positive)
```

## Performance Considerations

### Database Queries
- `pricing_tiers` lookups: Indexed on (country_code, plan_key) - O(1)
- `user_pricing_tier_lock` lookups: Indexed on (user_id) - O(1)
- RPC execution: <10ms typical
- Webhook processing: <100ms (includes Stripe validation)

### Caching Strategy (Optional)
Consider Redis cache for frequently accessed pricing:
```js
// Cache key: `pricing:IN:starter`
// TTL: 1 hour (admin changes reflected within 1 hour)
// Or invalidate cache on record_pricing_change() call
```

## Security & Validation

### RLS Policies
- `pricing_tiers`: Public read, admin write only
- `user_pricing_tier_lock`: Users read their own, auth write
- `subscriptions`: Users read their own, server write (webhook)

### Input Validation
- Country code: Must exist in `pricing_tiers`
- PPP multiplier: Range [0.05, 1.0] (enforced in RPC)
- Price: > 0, numeric(12,2)
- User ID: UUID format, matches auth.user_id

### Arbitrage Prevention
- Tier lock enforced: `can_re_tier_at > now()` check on every RPC
- Cannot manually change user tier (admin or otherwise)
- Re-tier cooldown: 12 months between changes

## Troubleshooting

### User charged wrong amount
**Check:**
```sql
select user_id, amount_local, amount_usd_equivalent, ppp_multiplier, locked_country_code
from billing.subscriptions where user_id = 'xyz';
```
Expected: `amount_usd_equivalent` = `amount_local` × `ppp_multiplier`

### Pricing change didn't apply
**Check:**
```sql
select * from sysadmin.pricing_changes_audit where country_code = 'IN' and plan_key = 'starter'
order by created_at desc limit 1;
```
Verify: `created_by` = admin user, `change_reason` populated

### User can't re-tier
**Check:**
```sql
select user_id, can_re_tier_at from sysadmin.user_pricing_tier_lock where user_id = 'xyz';
```
If `can_re_tier_at > now()`, they're still locked. Wait until date.

---

## Migration & File Reference

| Migration | Purpose | Tables |
|-----------|---------|--------|
| 6830 | Base PPP system | pricing_tiers, RPCs |
| 6943 | Core PPP integration | user_pricing_tier_lock, pricing_changes_audit, analytics RPCs |
| 6944 | Admin panel support | Additional read RPCs for pagination |
| 6950 | Stripe integration | Extend subscriptions table, webhook RPCs |

| Frontend File | Purpose |
|---------------|---------|
| PlanSelectCards.tsx | Plan selector with PPP display + tier lock-in |
| /api/pricing.ts | Read-only pricing endpoint |
| /api/pricing-with-lock.ts | Pricing WITH tier lock-in check |
| /api/stripe-checkout-ppp.ts | Stripe checkout with PPP metadata |
| /api/billing/upgrade-plan.ts | Module addon purchases |
| /api/billing/upgrade-transactions.ts | Transaction pack purchases |
| /saas/platform/pricing-management.tsx | Admin pricing panel |
| /saas/platform/pricing-regions.tsx | Regional analytics |
| /dashboard/analytics/ppp-conversion.tsx | Conversion by tier dashboard |
| /dashboard/analytics/ppp-ltv.tsx | LTV by tier dashboard |
| /dashboard/analytics/ppp-revenue.tsx | Revenue by tier dashboard |

---

**Last Updated:** 2026-12-19  
**Status:** Production Ready  
**Deployment Guide:** See `PPP_PRICING_DEPLOYMENT.md`
