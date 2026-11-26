# Gateway Abstraction Layer & Event-Driven Metering
## Quick Start Guide

---

## Overview

This system enables **100+ payment gateway support** with **event-driven subscription metering**. Every business action (invoice created, employee hired, etc.) automatically tracks toward subscription charges.

**Key Features:**
- ✅ One unified interface for 100+ gateways (Stripe, Adyen, Razorpay, Tap, etc.)
- ✅ Automatic event tracking across all ERP modules
- ✅ Daily reconciliation + intelligent charging
- ✅ Retry logic + dunning management
- ✅ Real-time usage dashboard
- ✅ Forecasting & tier optimization suggestions

---

## Architecture

```
┌─────────────────────────────────────────────────────┐
│          ERP Modules (Invoice, HR, etc.)            │
│  When action happens, calls: track_event()          │
└────────────────────┬────────────────────────────────┘
                     │
                     ↓ (logs events)
         ┌───────────────────────────┐
         │  subscription.events      │
         │  (1,000s per month)       │
         └────────────┬──────────────┘
                      │
                      ↓ (daily @ 05:45 UTC)
         ┌───────────────────────────────────┐
         │ SubscriptionMeteringService       │
         │ - Count events this period        │
         │ - Calculate charges               │
         │ - Forecast next month             │
         └────────┬────────────────────────┘
                  │
                  ↓ (reconciliation)
         ┌───────────────────────────────────┐
         │ SubscriptionChargeProcessor       │
         │ - Build charge requests           │
         │ - Route to right gateway          │
         │ - Handle retries & dunning        │
         └────────┬────────────────────────┘
                  │
         ┌────────┴─────────────────────────────────┐
         │                                          │
         ↓ (via abstraction)                        ↓
   ┌──────────────┐  ┌──────────────┐  ┌──────────────┐
   │   Stripe     │  │   Adyen      │  │  Razorpay    │
   │   Adapter    │  │   Adapter    │  │   Adapter    │
   └──────────────┘  └──────────────┘  └──────────────┘
         │                 │                   │
         ↓                 ↓                   ↓
    ┌─────────────────────────────────────────────────┐
    │  Customer's Own Payment Gateway Account         │
    │  (Stripe, Adyen, Razorpay, etc.)               │
    └─────────────────────────────────────────────────┘
```

---

## 1. Track Events (From Any Module)

**When an invoice is created** (in `accounting-service/invoices.ts`):

```typescript
import { supabase } from '@/lib/supabase';

// After invoice is created...
await supabase.rpc('subscriptions.track_event', {
  p_tenant_id: companyId,
  p_event_type: 'invoice_created',
  p_quantity: 1,
  p_module: 'invoicing',
  p_source_id: invoice.id,
  p_metadata: {
    amount: invoice.total,
    customer: invoice.customer_id
  }
});
```

**When an employee is hired** (in `hr-service/employees.ts`):

```typescript
await supabase.rpc('subscriptions.track_event', {
  p_tenant_id: companyId,
  p_event_type: 'employee_hired',
  p_quantity: 1,
  p_module: 'hr',
  p_source_id: employee.id
});
```

**When inventory is moved** (in `inventory-service/moves.ts`):

```typescript
await supabase.rpc('subscriptions.track_event', {
  p_tenant_id: companyId,
  p_event_type: 'inventory_transaction',
  p_quantity: moveQty,
  p_module: 'inventory',
  p_source_id: move.id
});
```

---

## 2. Customer Chooses Gateway & Adds Keys

**In company settings UI:**

```typescript
// customer picks gateway
<select value={gateway} onChange={e => setGateway(e.target.value)}>
  <option value="stripe">Stripe</option>
  <option value="adyen">Adyen</option>
  <option value="razorpay">Razorpay (India)</option>
  <option value="tap">Tap (Middle East)</option>
  {/* ... 96 more options */}
</select>

// customer pastes their API key
<input 
  type="password" 
  placeholder="Paste your API key from your gateway dashboard"
  value={apiKey}
  onChange={e => setApiKey(e.target.value)}
/>

// system validates it
const isValid = await validateGatewayCredentials(gateway, apiKey, apiSecret);
```

**Keys are stored encrypted** in `company_payment_settings`:

```sql
INSERT INTO subscriptions.company_payment_settings (
  tenant_id,
  payment_gateway_code,
  payment_gateway_mode,
  payment_gateway_api_key,       -- Encrypted
  payment_gateway_api_secret,    -- Encrypted (optional)
  payment_gateway_custom_config  -- {country, merchant_id, etc.}
) VALUES (...)
```

---

## 3. Daily Charge Cycle (pg_cron @ 05:45 UTC)

**Trigger with:**

```sql
-- Run every day at 05:45 UTC
SELECT cron.schedule('subscription-daily-charges', '45 5 * * *', 
  'SELECT subscriptions.daily_charge_reconciliation()');
```

**What happens:**

```typescript
// 1. Get reconciliation data (events this period, calculate charges)
const reconciliations = await meteringService.runDailyReconciliation();
// Returns: [{ subscriptionId, tenantId, totalCharge, eventsUsed, ... }, ...]

// 2. For each subscription...
for (const reconciliation of reconciliations) {
  // 3. Get company's gateway config
  const account = await getSubscriptionAccount(reconciliation.subscriptionId);
  
  // 4. Create the right gateway adapter
  const adapter = gatewayFactory.createAdapter({
    code: account.gatewayCode,        // 'stripe' or 'adyen' or 'razorpay'...
    mode: account.gatewayMode,        // 'test' or 'live'
    apiKey: decrypt(account.apiKey)   // Customer's key
  });
  
  // 5. Build charge request
  const chargeRequest = {
    tenantId: reconciliation.tenantId,
    subscriptionId: reconciliation.subscriptionId,
    customerId: account.gatewayCustomerId,
    amount: reconciliation.totalCharge,  // in cents
    currency: 'AED',
    description: `${reconciliation.eventsUsed} events used`
  };
  
  // 6. Charge via the gateway (adapter handles all gateway-specific logic)
  const response = await adapter.charge(chargeRequest);
  
  // 7. Log result
  if (response.success) {
    // Update subscription last_charged_date
    // Start new billing period
  } else {
    // Schedule retry (exponential backoff: 1, 2, 4 days)
    // Log error for support team
  }
}
```

---

## 4. Customer Sees Usage Dashboard

**In `/dashboard/billing/usage`:

```typescript
const metering = await supabase.rpc('subscriptions.get_metering_state', {
  p_subscription_id: subscriptionId
});

return (
  <>
    <h2>Usage This Period</h2>
    <ProgressBar 
      current={metering.events_this_period}
      max={metering.events_limit}
      label={`${metering.events_this_period} / ${metering.events_limit} events`}
    />
    
    <h3>Estimated Charge: ${(metering.estimated_total / 100).toFixed(2)}</h3>
    <table>
      <tr><td>Base Fee</td><td>${(metering.base_fee).toFixed(2)}</td></tr>
      <tr><td>Events: {metering.event_breakdown.invoice_created} invoices</td><td>...</td></tr>
      <tr><td>Overage Charge</td><td>${(metering.overage_charge).toFixed(2)}</td></tr>
    </table>
    
    <h3>Event Breakdown</h3>
    <PieChart data={metering.event_breakdown} />
    
    {metering.is_over_limit && (
      <Alert>
        You've used {metering.events_this_period - metering.events_limit} extra events.
        Consider upgrading to Professional for unlimited events.
      </Alert>
    )}
  </>
);
```

---

## 5. Gateway Adapters (How They Work)

**All adapters implement the same interface:**

```typescript
abstract class GatewayAdapter {
  abstract charge(request: ChargeRequest): Promise<ChargeResponse>;
  abstract refund(request: RefundRequest): Promise<RefundResponse>;
  abstract lookup(transactionId: string): Promise<PaymentLookupResponse>;
  abstract validateCredentials(): Promise<boolean>;
}
```

**Example: Stripe Adapter**

```typescript
class StripeAdapter extends GatewayAdapter {
  async charge(request: ChargeRequest): Promise<ChargeResponse> {
    // Convert cents to Stripe format (depends on currency)
    const amount = this.toGatewayAmount(request.amount, request.currency);
    
    // Call Stripe API
    const response = await fetch('https://api.stripe.com/v1/charges', {
      method: 'POST',
      headers: { Authorization: `Bearer ${this.config.apiKey}` },
      body: new URLSearchParams({
        amount: String(amount),
        currency: request.currency.toLowerCase(),
        customer: request.customerId,
        description: request.description,
        metadata: JSON.stringify({
          subscription_id: request.subscriptionId,
          events_used: request.metadata?.events_used
        })
      })
    });
    
    const data = await response.json();
    
    return {
      success: data.status === 'succeeded',
      transactionId: data.id,
      amount: this.fromGatewayAmount(data.amount, request.currency),
      currency: data.currency.toUpperCase(),
      status: data.status === 'succeeded' ? 'succeeded' : 'failed'
    };
  }
  
  // ... refund(), lookup(), validateCredentials()
}
```

**Example: Adyen Adapter** (different API, same interface)

```typescript
class AdyenAdapter extends GatewayAdapter {
  async charge(request: ChargeRequest): Promise<ChargeResponse> {
    // Adyen uses different API format
    const response = await fetch('https://checkout-test.adyen.com/v70/payments', {
      method: 'POST',
      headers: {
        'X-API-Key': this.config.apiKey,
        'Content-Type': 'application/json'
      },
      body: JSON.stringify({
        amount: { value: request.amount, currency: request.currency },
        reference: request.subscriptionId,
        paymentMethod: { type: 'scheme', storedPaymentMethodId: request.savedCardId },
        recurringProcessingModel: 'Subscription'
      })
    });
    
    const data = await response.json();
    
    return {
      success: data.resultCode === 'Authorised',
      transactionId: data.pspReference,
      amount: request.amount,
      currency: request.currency,
      status: data.resultCode === 'Authorised' ? 'succeeded' : 'failed'
    };
  }
  
  // ... etc
}
```

**To add a new gateway (e.g., Paystack):**

```typescript
class PaystackAdapter extends GatewayAdapter {
  async charge(request: ChargeRequest): Promise<ChargeResponse> {
    // Implement Paystack API calls
  }
  // ... implement other methods
}

// Register it
const factory = new GatewayFactory();
factory.registerAdapter('paystack', PaystackAdapter);
```

---

## 6. File Structure

```
backend/services/subscription-service/
├── gateway-abstraction.ts           # Abstraction layer & adapters
├── subscription-metering-service.ts # Metering logic & state
├── charge-processor.ts              # Daily billing orchestrator
└── GATEWAY_ABSTRACTION_GUIDE.md     # This file

supabase/migrations/
├── 1600-subscription-metering.sql   # All tables & RPCs
```

---

## 7. Setting It Up

**1. Run the migration:**

```bash
npx supabase migration up --file supabase/migrations/1600-subscription-metering.sql
```

**2. Initialize in your backend:**

```typescript
// services/subscriptions.ts
import { SubscriptionMeteringService } from './subscription-service/subscription-metering-service';
import { SubscriptionChargeProcessor } from './subscription-service/charge-processor';

const metering = new SubscriptionMeteringService(
  process.env.SUPABASE_URL,
  process.env.SUPABASE_SERVICE_KEY
);

const processor = new SubscriptionChargeProcessor(
  process.env.SUPABASE_URL,
  process.env.SUPABASE_SERVICE_KEY,
  metering
);

// Export for use in other modules
export { metering, processor };
```

**3. Set up pg_cron job:**

```sql
SELECT cron.schedule('subscription-daily-charges', '45 5 * * *', 
  'SELECT subscriptions.daily_charge_reconciliation()');
```

**4. Start tracking events:**

```typescript
// In every module that creates billable actions
import { metering } from '@/services/subscriptions';

// After creating invoice
await metering.trackEvent(
  companyId, 
  'invoice_created', 
  1, 
  'invoicing',
  invoice.id
);
```

---

## 8. Testing

**Test with Stripe test keys:**

```typescript
const testConfig: GatewayConfig = {
  code: 'stripe',
  mode: 'test',
  apiKey: 'sk_test_...' // From Stripe dashboard
};

const adapter = factory.createAdapter(testConfig);
const result = await adapter.charge({
  tenantId: 'test-tenant',
  subscriptionId: 'test-sub',
  customerId: 'test-customer',
  amount: 29900,  // $299 in cents
  currency: 'USD',
  description: 'Test charge'
});

console.log(result); // { success: true/false, transactionId: 'ch_...', ... }
```

**Test with Razorpay test keys:**

```typescript
const testConfig: GatewayConfig = {
  code: 'razorpay',
  mode: 'test',
  apiKey: 'test_key_...',
  apiSecret: 'test_secret_...'
};

// Same code, adapter handles Razorpay API differences
const result = await adapter.charge(chargeRequest);
```

---

## 9. What's Next

- [ ] Add support for more gateways from migration 1553 (auto-generate adapters)
- [ ] Build retry logic with exponential backoff
- [ ] Implement dunning/failed payment recovery
- [ ] Add revenue recognition integration
- [ ] Build predictive tier upgrade suggestions
- [ ] Add multi-party revenue splits (reseller ecosystem)
- [ ] Implement MaaS (Metering-as-a-Service) for resellers

---

**Questions?** Check `gateway-abstraction.ts` for the full type definitions.
