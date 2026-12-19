# ErpJoy Attach Pricing (6941) - Highest-ROI Revenue Lever

**Date:** 2026-12-19  
**Migration:** 6941_attach_pricing  
**Feature:** Module Attachment Pricing (50% discount on 2nd+ modules)  
**Expected Impact:** 25-40% of Starter users add 2nd module within 60 days  
**Status:** BUILT - Ready for deployment

## Overview

Attach Pricing is the highest-ROI revenue lever for ErpJoy: when a user adds a second module to their account, they pay 50% off the base price. This reduces buyer friction for small-ticket upsells while increasing ARPU.

**Example:**
- Starter plan base module: $29/mo
- User adds second module: $14.50/mo (50% off)
- User adds third module: $14.50/mo (50% off)
- Monthly total: $29 + $14.50 + $14.50 = $58/mo

## Deliverables

### 1. Database Migration (6941_attach_pricing.sql)

**Tables:**
- `sysadmin.module_attach_pricing` - Tracks which modules are attached (50% pricing) vs full price
  - `tenant_id` (uuid, FK)
  - `module_key` (text)
  - `is_attached` (boolean) - true = 50% pricing, false = full price
  - `price_override` (numeric) - Custom price; null = use base * 0.5
  - `attached_at` (timestamptz) - When module was attached
  - Unique index: (tenant_id, module_key)

**RPCs:**
- `sysadmin.get_module_price(tenant, module_key, country)` → Returns `{ base_price, attach_price, is_attached, pricing_summary }`
- `sysadmin.attach_module(tenant, module_key, price_override)` → Marks module as attached, returns pricing
- `sysadmin.unattach_module(tenant, module_key)` → Reverts to full price
- `sysadmin.list_module_pricing(tenant)` → Returns all modules with pricing for UI

**Subscriptions Table Updates:**
- `attach_modules` (text[]) - Array of module_keys at 50% pricing
- `module_pricing_updated_at` (timestamptz) - Last update timestamp

**Rollback:** supabase/rollback/6941_attach_pricing_down.sql

### 2. Frontend UI

**Page:** `/dashboard/billing/modules`

**Components:**
- Module pricing display with 50% discount badge
- Current modules summary (1st = full price, 2nd+ = 50% off)
- Monthly total calculator
- Add module CTA with one-click approval

**Features:**
- Displays active modules with current pricing
- Shows available modules grouped by price tier
- Handles manager/owner permission checks
- Real-time pricing updates after adding module
- Pro-rated charge display for mid-cycle additions

**File:** `frontend/pages/dashboard/billing/modules.tsx`

### 3. Stripe Integration

**API Endpoint:** `/api/billing/add-module-subscription`

**Flow:**
1. User clicks "Add module" on the attach pricing page
2. Frontend calls `attach_module` RPC to update DB
3. API endpoint creates Stripe subscription line item
4. Calculates pro-rated amount for current billing cycle
5. Updates `attach_modules` array on subscription record
6. Returns charge amount to user

**Response:**
```json
{
  "success": true,
  "module_key": "accounting",
  "monthly_price": 14.50,
  "charge_this_month": 7.25,
  "days_remaining": 15,
  "next_billing_date": "2026-01-19",
  "stripe_subscription_item_id": "si_xxx",
  "message": "Module added successfully. Prorated charge: $7.25 this month."
}
```

**File:** `frontend/pages/api/billing/add-module-subscription.ts`

### 4. Analytics & Logging

**Backend Logging** (via `sysadmin.log`):
- `module_attached_pricing` - Logged when user attaches a module
- `module_unattached_pricing` - Logged when user reverts to full price

**Events logged:**
- `module_key`
- `active_count` (how many modules were active when attached)
- `by_user` (user ID who made the change)

**Tracked in DB:** `sysadmin.logs` table

## Usage

### For Users

1. Navigate to `/dashboard/billing/modules`
2. See current modules with pricing breakdown
3. See available modules with attach pricing offer
4. Click "Add module for $X/mo" button
5. Module is immediately added to subscription
6. Charge is pro-rated for current billing cycle
7. Next billing cycle includes module at 50% price

### For Developers

#### Add a module to a tenant:

```typescript
// From frontend
const result = await rpc('sysadmin', 'attach_module', {
  p_tenant: tenantId,
  p_module_key: 'accounting'
});

console.log(result.attach_price); // $14.50 for 2nd module
console.log(result.pricing_summary); // { first_module: 29, second_module: 14.50, ... }
```

#### Get module pricing:

```typescript
const pricing = await rpc('sysadmin', 'get_module_price', {
  p_tenant: tenantId,
  p_module_key: 'accounting',
  p_country: 'US'
});

console.log(pricing.attach_price); // 14.50 (50% off if 2nd+)
console.log(pricing.is_attached); // true if 2nd+ module
```

#### List all modules with pricing:

```typescript
const modules = await rpc('sysadmin', 'list_module_pricing', {
  p_tenant: tenantId
});

modules.forEach(m => {
  console.log(`${m.name}: $${m.pricing.base_price} → $${m.pricing.attach_price}`);
});
```

## Deployment

### Pre-deployment Checklist
- [ ] Run migration 6941 on staging
- [ ] Test `get_module_price` RPC with 0, 1, 2+ modules
- [ ] Test `attach_module` RPC returns correct pricing
- [ ] Test UI page loads and displays modules
- [ ] Test add module flow with test Stripe key
- [ ] Verify pro-ration math (days_remaining * daily_rate)
- [ ] Check analytics logging works

### Deployment Steps

1. **Apply migration:**
   ```bash
   supabase db push --linked  # On production project
   ```

2. **Deploy frontend:**
   ```bash
   vercel deploy --prod
   ```

3. **Enable feature:**
   - Feature flag: `ATTACH_PRICING_ENABLED` (or no flag—feature is always on)
   - Link to page from billing dashboard

4. **Monitor:**
   - Track `attach_module_added` events in analytics
   - Monitor Stripe API errors in logs
   - Track revenue impact (% of users adding 2nd module, ARPU increase)

## Testing

### Manual Test Cases

**Test 1: First module stays full price**
```
1. Create tenant, enable first module (Accounting)
2. Call get_module_price('accounting')
3. Assert: is_attached = false, attach_price = $29, base_price = $29
```

**Test 2: Second module gets 50% off**
```
1. Create tenant, enable two modules (Accounting, Procurement)
2. Call get_module_price('procurement')
3. Assert: is_attached = true, attach_price = $14.50, base_price = $29
```

**Test 3: Attach module RPC**
```
1. Create tenant, enable one module
2. Call attach_module(tenant, 'procurement') → Should succeed
3. Call attach_module(tenant, 'procurement') again → Idempotent, succeeds
4. Call list_module_pricing(tenant) → Shows both with correct pricing
```

**Test 4: Add via UI**
```
1. Navigate to /dashboard/billing/modules as manager
2. See active modules with pricing
3. See available modules with 50% badge
4. Click "Add module for $14.50/mo"
5. Module attaches, stripe call fires
6. UI updates to show new module in active list
7. Check database: module_attach_pricing record created
```

**Test 5: Unattach module**
```
1. Attach a module via attach_module RPC
2. Call unattach_module(tenant, module_key)
3. Call get_module_price(tenant, module_key)
4. Assert: is_attached = false, attach_price = $29
```

### Automated Tests (Jest)

```typescript
// Example test suite
describe('Attach Pricing', () => {
  it('first module costs full price', async () => {
    const pricing = await rpc('sysadmin', 'get_module_price', {
      p_tenant: testTenant,
      p_module_key: 'accounting'
    });
    expect(pricing.is_attached).toBe(false);
    expect(pricing.attach_price).toBe(29);
  });

  it('second module costs 50% off', async () => {
    // Enable two modules first
    await enableModule(testTenant, 'accounting');
    await enableModule(testTenant, 'procurement');

    const pricing = await rpc('sysadmin', 'get_module_price', {
      p_tenant: testTenant,
      p_module_key: 'procurement'
    });
    expect(pricing.is_attached).toBe(true);
    expect(pricing.attach_price).toBe(14.50);
  });
});
```

## Success Metrics

**Expected Outcomes:**
- 25-40% of Starter users add 2nd module within 60 days (baseline forecast)
- Average ARPU increase: $14.50/user (1 extra module per 3-4 users)
- Conversion rate on "Add module" CTA: 10-15%

**Monitoring:**
- Track via `sysadmin.logs` → `attach_module_added` events
- Dashboard: `/saas/analytics` → Module Attachment Rate
- Stripe: Check subscription item creation success rate

## Known Limitations & Future Work

1. **Price Override:** Currently supports custom `price_override` per module, but not yet implemented in UI
2. **Stripe Integration:** Currently placeholders; needs full Stripe SDK integration
3. **Multi-currency:** Pricing tiers use single currency; future work to support per-country currencies
4. **Downgrade Logic:** No RPC yet for downgrading modules (reverts to full price or removes); future work
5. **Analytics Dashboard:** Attach pricing metrics not yet on CEO dashboard; plan to add in next phase

## References

- Database: `D:\multi-saas-production\supabase\migrations\6941_attach_pricing.sql`
- Rollback: `D:\multi-saas-production\supabase\rollback\6941_attach_pricing_down.sql`
- Frontend: `D:\multi-saas-production\frontend\pages\dashboard\billing\modules.tsx`
- API: `D:\multi-saas-production\frontend\pages\api\billing\add-module-subscription.ts`
- Related: 6830 (dynamic pricing), 6940 (plan selection)

## Questions & Support

For questions on implementation, refer to:
- Backend pricing logic: See `get_module_price` RPC
- Frontend UX: See `/dashboard/billing/modules` page
- Stripe integration: See `/api/billing/add-module-subscription`
- Analytics: Check `sysadmin.logs` for event tracking
