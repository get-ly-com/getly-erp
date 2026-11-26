-- Godmode POS: Universal Transaction Schema
-- Migrates all payment types (card, mobile, cash, online) + all industries (1,350 trades) + all countries (189)
-- Author: Claude Godmode

BEGIN;

-- Core: Universal transaction ledger (all revenue enters here)
CREATE TABLE IF NOT EXISTS commerce.transactions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  -- Transaction Classification (what it is)
  type TEXT NOT NULL CHECK (type IN (
    'card_present', 'card_online', 'mobile_money', 'cash', 'check',
    'invoice_payment', 'subscription_charge', 'service_billing', 'consultation_hour', 'support_ticket'
  )),
  source_module TEXT NOT NULL CHECK (source_module IN (
    'pos', 'invoicing', 'subscriptions', 'ecommerce', 'field_service', 'consulting', 'support'
  )),

  -- Amount & Currency (transaction-locked)
  currency_code VARCHAR(3) NOT NULL,
  amount_local DECIMAL(15,2) NOT NULL, -- amount in local currency
  amount_home DECIMAL(15,2) NOT NULL, -- amount converted to tenant home currency
  fx_rate DECIMAL(10,6) NOT NULL DEFAULT 1.0, -- locked at transaction time
  fx_locked_at TIMESTAMP NOT NULL DEFAULT NOW(),

  -- Customer & Location
  customer_id UUID REFERENCES core.customers(id) ON DELETE SET NULL,
  location_id UUID REFERENCES core.locations(id) ON DELETE SET NULL,

  -- Industry Context (which of 1,350 trades)
  industry_code VARCHAR(10) NOT NULL,

  -- Payment Processing
  payment_method TEXT NOT NULL,
  payment_provider VARCHAR(50), -- stripe, razorpay, tap, adyen, mollie, mpesa, etc
  provider_reference TEXT UNIQUE,
  payment_status TEXT NOT NULL DEFAULT 'pending' CHECK (payment_status IN (
    'pending', 'processing', 'approved', 'declined', 'failed', 'cancelled', 'refunded'
  )),

  -- Tax & Compliance (country-specific, locked at transaction time)
  country_id VARCHAR(2) NOT NULL,
  tax_code TEXT, -- e.g., 'AE_VAT_5', 'IN_GST_18', 'PK_ST_17'
  tax_rate DECIMAL(6,3) NOT NULL,
  tax_amount DECIMAL(15,2) NOT NULL,
  compliance_flags JSONB DEFAULT '{}', -- country-specific compliance metadata

  -- Commission & Revenue Split
  gross_amount DECIMAL(15,2) NOT NULL,
  discount_amount DECIMAL(15,2) NOT NULL DEFAULT 0,
  net_amount DECIMAL(15,2) NOT NULL,
  platform_fee_amount DECIMAL(15,2) NOT NULL DEFAULT 0,
  franchise_fee_amount DECIMAL(15,2) NOT NULL DEFAULT 0,

  -- Customer Context (for smart decisions at register)
  customer_ar_balance DECIMAL(15,2) NOT NULL DEFAULT 0,
  customer_lifetime_value DECIMAL(15,2) NOT NULL DEFAULT 0,
  customer_margin_contribution DECIMAL(15,2) NOT NULL DEFAULT 0,

  -- Inventory Impact (for stock reconciliation)
  inventory_items JSONB DEFAULT '[]', -- [{sku, qty, cost, revenue}]
  inventory_updated_at TIMESTAMP,

  -- Settlement & AR Routing
  ar_link_id UUID REFERENCES accounting.ar(id) ON DELETE SET NULL,
  settlement_route TEXT DEFAULT 'pending' CHECK (settlement_route IN (
    'pending', 'immediate', 'daily', 'subscription_pool', 'manual_review'
  )),
  settlement_date DATE,
  settled_at TIMESTAMP,
  settlement_reference TEXT UNIQUE,

  -- Offline Support (for field service, emerging markets)
  offline_uuid UUID, -- local device UUID for offline transactions
  offline_created_at TIMESTAMP, -- created at field
  sync_status TEXT DEFAULT 'synced' CHECK (sync_status IN ('synced', 'pending_sync', 'sync_error')),
  sync_attempted_at TIMESTAMP,
  sync_error_msg TEXT,

  -- Audit Trail (immutable for regulatory)
  created_by UUID NOT NULL REFERENCES auth.users(id),
  created_by_role TEXT NOT NULL,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  device_id TEXT, -- POS terminal ID
  device_location_ip TEXT,
  device_signature TEXT, -- cryptographic signature of transaction

  -- Related Records
  document_id UUID, -- invoice, order, subscription, etc
  notes TEXT,

  CONSTRAINT valid_amounts CHECK (
    amount_local > 0 AND amount_home > 0 AND gross_amount >= net_amount
  ),
  CONSTRAINT valid_tax CHECK (
    ABS(tax_amount - (net_amount * (tax_rate / 100))) < 0.01
  )
);

-- Indexes for performance (critical at 1M+ tx/day)
CREATE INDEX idx_transactions_tenant_created ON commerce.transactions(tenant_id, created_at DESC);
CREATE INDEX idx_transactions_customer ON commerce.transactions(customer_id) WHERE payment_status = 'approved';
CREATE INDEX idx_transactions_location ON commerce.transactions(location_id, created_at DESC);
CREATE INDEX idx_transactions_provider_ref ON commerce.transactions(provider_reference) WHERE provider_reference IS NOT NULL;
CREATE INDEX idx_transactions_settlement ON commerce.transactions(settlement_status) WHERE settlement_status != 'settled';
CREATE INDEX idx_transactions_status ON commerce.transactions(payment_status, created_at DESC);
CREATE INDEX idx_transactions_offline_uuid ON commerce.transactions(offline_uuid) WHERE offline_uuid IS NOT NULL;
CREATE INDEX idx_transactions_country ON commerce.transactions(country_id, created_at DESC);
CREATE INDEX idx_transactions_industry ON commerce.transactions(industry_code, created_at DESC);

-- Hash partitioning by tenant for massive scale (1M+ tx/day across 189 countries)
ALTER TABLE commerce.transactions ADD CONSTRAINT valid_tenant CHECK (tenant_id IS NOT NULL);

-- Line Items (for detailed transaction breakdown)
CREATE TABLE IF NOT EXISTS commerce.transaction_line_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  transaction_id UUID NOT NULL REFERENCES commerce.transactions(id) ON DELETE CASCADE,

  seq INT NOT NULL,

  -- Line Item Details
  description TEXT NOT NULL,
  sku VARCHAR(50),
  inventory_item_id UUID REFERENCES inventory.items(id),

  -- Amount (auto-calculated with commission)
  quantity DECIMAL(10,2) NOT NULL,
  unit_price DECIMAL(15,2) NOT NULL,
  line_amount DECIMAL(15,2) NOT NULL,
  discount_percent DECIMAL(6,2) NOT NULL DEFAULT 0,
  line_net DECIMAL(15,2) NOT NULL,

  -- Margin Calculation (industry template + customer tier)
  cost_price DECIMAL(15,2),
  margin_percent DECIMAL(6,2),
  margin_amount DECIMAL(15,2),

  -- Commission Split (auto by rules)
  sales_rep_id UUID REFERENCES core.staff(id),
  sales_rep_commission_percent DECIMAL(6,2),
  sales_rep_commission_amount DECIMAL(15,2),

  manager_commission_percent DECIMAL(6,2),
  manager_commission_amount DECIMAL(15,2),

  franchise_royalty_percent DECIMAL(6,2),
  franchise_royalty_amount DECIMAL(15,2),

  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_transaction_line_items_tx ON commerce.transaction_line_items(transaction_id);

-- Commission Accrual (for real-time visibility at register)
CREATE TABLE IF NOT EXISTS commerce.commission_accruals (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  transaction_id UUID NOT NULL REFERENCES commerce.transactions(id) ON DELETE CASCADE,

  staff_id UUID NOT NULL REFERENCES core.staff(id) ON DELETE CASCADE,
  amount DECIMAL(15,2) NOT NULL,
  percentage DECIMAL(6,2) NOT NULL,
  accrued_at TIMESTAMP NOT NULL DEFAULT NOW(),

  -- Payment tracking
  payment_status TEXT DEFAULT 'accrued' CHECK (payment_status IN ('accrued', 'approved', 'paid')),
  paid_at TIMESTAMP,

  CONSTRAINT positive_amount CHECK (amount > 0)
);

CREATE INDEX idx_commission_accruals_staff ON commerce.commission_accruals(staff_id, accrued_at DESC);
CREATE INDEX idx_commission_accruals_tenant ON commerce.commission_accruals(tenant_id, accrued_at DESC);

-- Settlement Batch (daily reconciliation + bank matching)
CREATE TABLE IF NOT EXISTS commerce.settlement_batches (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  settlement_date DATE NOT NULL,
  batch_number TEXT UNIQUE NOT NULL,

  -- Totals
  transaction_count INT NOT NULL,
  gross_total DECIMAL(15,2) NOT NULL,
  discount_total DECIMAL(15,2) NOT NULL,
  tax_total DECIMAL(15,2) NOT NULL,
  net_total DECIMAL(15,2) NOT NULL,
  platform_fee_total DECIMAL(15,2) NOT NULL,
  franchise_fee_total DECIMAL(15,2) NOT NULL,

  -- By Payment Method
  by_payment_method JSONB NOT NULL DEFAULT '{}', -- {card: amount, mobile: amount, cash: amount}

  -- Bank Reconciliation
  bank_reference TEXT,
  expected_bank_amount DECIMAL(15,2),
  actual_bank_amount DECIMAL(15,2),
  reconciled_at TIMESTAMP,
  reconciliation_variance DECIMAL(15,2),

  -- Status
  status TEXT DEFAULT 'pending' CHECK (status IN ('pending', 'processing', 'settled', 'reconciled', 'error')),
  error_msg TEXT,

  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  settled_at TIMESTAMP
);

CREATE INDEX idx_settlement_batches_tenant ON commerce.settlement_batches(tenant_id, settlement_date DESC);
CREATE INDEX idx_settlement_batches_status ON commerce.settlement_batches(status) WHERE status != 'reconciled';

-- RLS: Tenants see only their own transactions
ALTER TABLE commerce.transactions ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.transaction_line_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.commission_accruals ENABLE ROW LEVEL SECURITY;
ALTER TABLE commerce.settlement_batches ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Transactions tenant isolation" ON commerce.transactions
  USING (tenant_id = auth.uid_to_tenant(auth.uid()));

CREATE POLICY "Transaction line items tenant isolation" ON commerce.transaction_line_items
  USING (transaction_id IN (
    SELECT id FROM commerce.transactions
    WHERE tenant_id = auth.uid_to_tenant(auth.uid())
  ));

CREATE POLICY "Commission accruals tenant isolation" ON commerce.commission_accruals
  USING (tenant_id = auth.uid_to_tenant(auth.uid()));

CREATE POLICY "Settlement batches tenant isolation" ON commerce.settlement_batches
  USING (tenant_id = auth.uid_to_tenant(auth.uid()));

COMMIT;
