# Dynamic Pricing by Country - ErpJoy Implementation Guide

## Overview

ErpJoy now supports **dynamic pricing by country** using Purchasing Power Parity (PPP) multipliers. The same products are priced differently across regions to reflect local economic conditions while maintaining fair value.

## Architecture

### 1. Database Layer (Supabase)

**Migration**: `6830_dynamic_pricing_by_country.sql`

#### Tables
- `sysadmin.pricing_tiers`: Stores regional pricing data
  - `country_code`: ISO 3166-1 alpha-2 (e.g., 'AE', 'US', 'IN')
  - `plan_key`: Plan type ('free', 'starter', 'pro', 'enterprise')
  - `local_currency`: ISO 4217 currency code (e.g., 'AED', 'USD', 'INR')
  - `local_price`: Price in local currency
  - `ppp_multiplier`: PPP multiplier (1.0 = USD baseline, 0.1 = 10% of USD)
  - `region`: Geographic grouping (for analytics)

#### Pricing Tiers Reference

| Region | Countries | PPP Multiplier | Example |
|--------|-----------|----------------|---------|
| Middle East | AE, SA | 1.0x (Base) | $29 USD → 99 AED |
| US/EU | US, GB, DE, FR | 1.0x (Base) | $29 USD → €26 EUR |
| India/SEA | IN, PH, TH, VN | 0.1-0.15x | $29 USD → ₹299 INR |
| Africa | NG, KE, ZA | 0.15x | $29 USD → ₦11,999 NGN |

#### RPCs

```sql
-- Get pricing for specific country + plan
sysadmin.get_plan_price_by_country(country_code, plan_key)
  → { country_code, plan_key, currency, amount, ppp_multiplier, region, label }

-- Get all plans for a country
sysadmin.get_all_pricing_by_country(country_code)
  → [{ country_code, plan_key, currency, amount, ppp_multiplier, region }, ...]

-- Admin: Update pricing tier
sysadmin.upsert_pricing_tier(country_code, plan_key, currency, local_price, ppp_multiplier, region)
  → { id, country_code, plan_key, currency, amount, ppp_multiplier }
```

### 2. Frontend Layer

#### Components

**`PlanSelectCards.tsx`**
- Displays plan options with dynamic pricing
- Auto-detects user's country
- Allows manual country selection
- Responsive grid layout

Usage:
```tsx
import PlanSelectCards from '@/components/PlanSelectCards';

export default function PricingPage() {
  const [selectedPlan, setSelectedPlan] = useState('starter');
  const [pricing, setPricing] = useState(null);

  return (
    <PlanSelectCards
      country="US"  // Optional: defaults to detected country
      selectedPlan={selectedPlan}
      onSelect={(plan, pricing) => {
        setSelectedPlan(plan);
        setPricing(pricing);
      }}
    />
  );
}
```

#### Utilities

**`lib/dynamicPricing.ts`**

```typescript
// Get pricing for a country+plan
const pricing = await getPlanPricing('US', 'starter');

// Get all pricing for a country
const allPlans = await getAllCountryPricing('IN');

// Detect user's country (with fallbacks)
const country = await detectUserCountry();

// Save user's country preference
saveCountryPreference('IN');

// Format pricing for display
const displayPrice = formatPricing(pricing);  // → "$29.00"
```

#### Styling

**`styles/plan-select-cards.module.css`**
- Responsive grid (auto-fit, min 250px)
- Hover effects and transitions
- Selected state styling
- Mobile-optimized layout

### 3. API Layer

#### Pricing Endpoint

**`GET /api/pricing`**

Query parameters:
- `country` (required): ISO country code (e.g., 'US', 'IN', 'AE')
- `plan` (optional): Plan key ('starter', 'pro', etc.). If omitted, returns all plans.

Response:
```json
{
  "country_code": "IN",
  "plan_key": "starter",
  "currency": "INR",
  "amount": "299",
  "ppp_multiplier": "0.1",
  "region": "asia-pacific",
  "label": "Starter"
}
```

#### Stripe Checkout

**`POST /api/stripe-checkout`**

Request:
```json
{
  "plan": "starter",
  "country": "IN",
  "successUrl": "https://app.erpjoy.com/billing/success",
  "cancelUrl": "https://app.erpjoy.com/billing/cancel"
}
```

Response:
```json
{
  "id": "cs_live_...",
  "url": "https://checkout.stripe.com/pay/...",
  "object": "checkout.session"
}
```

Stores session metadata:
- `stripe_session_id`: Stripe session ID
- `plan_key`: Selected plan
- `country_code`: User's country
- `currency_code`: Currency used for charge
- `ppp_multiplier`: PPP multiplier applied
- `amount`: Final charge amount

## Flow Diagram

```
User visits signup page
         ↓
[Auto-detect country] OR [User selects country]
         ↓
Fetch pricing from /api/pricing?country=IN&plan=starter
         ↓
Display PlanSelectCards with local pricing
         ↓
User selects plan
         ↓
Create Stripe session with local currency via /api/stripe-checkout
         ↓
Stripe charges in local currency (INR, AED, etc.)
         ↓
Store currency_code in subscriptions table
```

## Implementation Checklist

- [x] Database migration (6830) created with pricing tiers
- [x] RPCs for fetching and updating pricing
- [x] Frontend `/api/pricing` endpoint
- [x] Frontend `/api/stripe-checkout` endpoint
- [x] `PlanSelectCards` React component
- [x] `dynamicPricing.ts` utility library
- [x] CSS styling for plan cards
- [ ] Integrate `PlanSelectCards` into signup flow
- [ ] Add country geolocation service (Cloudflare, MaxMind, or IP geolocation API)
- [ ] Update Stripe webhook handler to store currency_code
- [ ] Add admin panel to manage pricing tiers
- [ ] Testing: Verify pricing by country
- [ ] Testing: Test Stripe payment in different currencies

## Integration Steps

### 1. Apply Database Migration

```bash
# From repo root
supabase migration up

# Or manually in Supabase dashboard
# Copy contents of 6830_dynamic_pricing_by_country.sql into SQL editor
```

### 2. Update Signup/Pricing Page

```tsx
// pages/billing/choose-plan.tsx
import { useRouter } from 'next/router';
import { useState } from 'react';
import PlanSelectCards from '@/components/PlanSelectCards';

export default function ChoosePlanPage() {
  const router = useRouter();
  const [selectedPlan, setSelectedPlan] = useState('starter');
  const [pricing, setPricing] = useState(null);

  const handleSelectPlan = async (plan, pricing) => {
    setSelectedPlan(plan);
    setPricing(pricing);

    if (plan === 'free') {
      // Start free trial directly
      await router.push('/dashboard/setup');
    } else {
      // Proceed to Stripe checkout
      const response = await fetch('/api/stripe-checkout', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          plan,
          country: router.query.country || 'US',
          successUrl: `${window.location.origin}/billing/success`,
          cancelUrl: `${window.location.origin}/billing/choose-plan`
        })
      });

      const session = await response.json();
      if (session.url) window.location.href = session.url;
    }
  };

  return (
    <div>
      <h1>Choose Your Plan</h1>
      <PlanSelectCards
        country={router.query.country as string}
        selectedPlan={selectedPlan}
        onSelect={handleSelectPlan}
      />
    </div>
  );
}
```

### 3. Update Stripe Webhook Handler

Store the `currency_code` from metadata in the subscriptions table when processing successful payments.

```typescript
// In your Stripe webhook handler
const session = stripeEvent.data.object;
const { currency } = session;  // e.g., 'inr', 'aed', 'usd'

await supabase
  .from('billing.subscriptions')
  .update({ currency_code: currency.toUpperCase() })
  .eq('stripe_customer_id', session.customer);
```

### 4. Add Geolocation (Optional but Recommended)

For automatic country detection, add geolocation service:

```typescript
// In _app.tsx or middleware
import { getCountryFromIP } from '@/lib/geolocation';

export async function getInitialProps() {
  const country = await getCountryFromIP();
  window.__DETECTED_COUNTRY = country;
}
```

Options:
- **Cloudflare**: Free with Cloudflare CDN (`CF-IPCountry` header)
- **MaxMind**: GeoLite2 (free, self-hosted)
- **IP Geolocation API**: Third-party service (usually paid)

## Admin Panel Integration

Add pricing management to admin dashboard:

```tsx
// pages/admin/pricing.tsx
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';

export default function PricingAdmin() {
  const [tiers, setTiers] = useState([]);

  const updatePricing = async (countryCode, planKey, currency, amount, multiplier) => {
    const result = await rpc('sysadmin', 'upsert_pricing_tier', {
      p_country_code: countryCode,
      p_plan_key: planKey,
      p_currency: currency,
      p_local_price: amount,
      p_ppp_multiplier: multiplier
    });
    
    setTiers([...tiers, result]);
  };

  return (
    <div>
      <h2>Pricing Tiers</h2>
      {/* Table with editable fields for each country+plan combination */}
    </div>
  );
}
```

## Testing

### Test Cases

1. **Pricing API**
   ```bash
   curl 'http://localhost:3000/api/pricing?country=IN&plan=starter'
   # Should return INR pricing ≈ 299 INR (10% of $29)
   ```

2. **Plan Selection**
   - Change country selector
   - Verify prices update correctly
   - Verify correct currency displays

3. **Stripe Payment**
   - Use test Stripe account
   - Charge in different currencies (INR, AED, etc.)
   - Verify currency_code stored in subscriptions

4. **Free Plan**
   - Free plan should not prompt for Stripe checkout

## Performance Considerations

- Pricing data is cached on the client (localStorage)
- API endpoint is stateless and can be cached (CDN)
- Database queries use indexed columns (country_code, plan_key)
- Consider implementing `SWR` or `React Query` for pricing updates

## Future Enhancements

1. **Dynamic Rate Updates**: Auto-sync PPP multipliers with market data
2. **Coupon Support**: Country-specific discounts
3. **Localization**: Translate plan names and descriptions by region
4. **Analytics**: Track conversion rates by region and pricing tier
5. **A/B Testing**: Test different pricing in specific regions
6. **Invoicing**: Generate invoices with proper currency formatting

## Troubleshooting

| Issue | Solution |
|-------|----------|
| Pricing shows as $0 for all countries | Check that `pricing_tiers` table is populated |
| Stripe checkout fails | Verify Stripe secret key in env vars |
| Currency not stored | Update webhook handler to capture currency from session |
| Country not detected | Test geolocation service, manually set query param |

## References

- [Purchasing Power Parity (PPP) - Wikipedia](https://en.wikipedia.org/wiki/Purchasing_power_parity)
- [Stripe Checkout Documentation](https://stripe.com/docs/payments/checkout)
- [ISO 4217 Currency Codes](https://www.iso.org/iso-4217-currency-codes.html)
- [Supabase RPC Documentation](https://supabase.com/docs/reference/postgresql/functions)
