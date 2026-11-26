-- Migration 1600: Event-Driven Subscription Metering
-- Tracks business events and calculates subscription charges
-- Supports all 100+ payment gateways with intelligent metering

-- ========================================
-- 1. SUBSCRIPTION TIERS (pre-defined plans)
-- ========================================

CREATE TABLE IF NOT EXISTS subscriptions.tiers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  code TEXT NOT NULL UNIQUE,
  name TEXT NOT NULL,
  description TEXT,

  -- Metering limits
  max_events INT NOT NULL DEFAULT 1000, -- -1 for unlimited

  -- Pricing (all amounts in cents)
  base_fee_cents INT NOT NULL DEFAULT 29900, -- $299.00/month
  per_event_fee_cents INT NOT NULL DEFAULT 0,
  overage_fee_cents INT NOT NULL DEFAULT 50, -- $0.50 per event over limit

  -- Configuration
  active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_subscription_tiers_code ON subscriptions.tiers(code);
CREATE INDEX idx_subscription_tiers_active ON subscriptions.tiers(active);

-- ========================================
-- 2. SUBSCRIPTIONS (active customer subscriptions)
-- ========================================

CREATE TABLE IF NOT EXISTS subscriptions.subscriptions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES core.companies(id) ON DELETE CASCADE,

  -- Tier & billing
  tier_id UUID NOT NULL REFERENCES subscriptions.tiers(id),
  billing_cycle_days INT NOT NULL DEFAULT 30,
  billing_period_start TIMESTAMP DEFAULT now(),
  billing_period_end TIMESTAMP DEFAULT now() + INTERVAL '30 days',

  -- Payment gateway (bring your own)
  payment_gateway_code TEXT NOT NULL, -- 'stripe', 'adyen', 'razorpay', etc.
  payment_gateway_mode TEXT NOT NULL CHECK (payment_gateway_mode IN ('test', 'live')),
  payment_gateway_api_key TEXT NOT NULL, -- Encrypted
  payment_gateway_api_secret TEXT, -- Encrypted, optional
  payment_gateway_custom_config JSONB, -- Gateway-specific settings (merchant_id, etc.)
  payment_gateway_customer_id TEXT, -- Customer ID in the gateway

  -- Status & tracking
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'paused', 'canceled')),
  last_charged_date TIMESTAMP,
  last_charge_amount_cents INT,

  -- Metadata
  metadata JSONB,
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_subscriptions_tenant ON subscriptions.subscriptions(tenant_id);
CREATE INDEX idx_subscriptions_status ON subscriptions.subscriptions(status);
CREATE INDEX idx_subscriptions_tier ON subscriptions.subscriptions(tier_id);

-- ========================================
-- 3. BUSINESS EVENTS (tracked throughout ERP)
-- ========================================

CREATE TABLE IF NOT EXISTS subscriptions.events (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  subscription_id UUID NOT NULL REFERENCES subscriptions.subscriptions(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL,

  -- Event details
  event_type TEXT NOT NULL, -- 'invoice_created', 'employee_hired', 'inventory_transaction', etc.
  quantity INT NOT NULL DEFAULT 1,

  -- Source information
  module TEXT, -- 'invoicing', 'hr', 'inventory', etc.
  source_id TEXT, -- Invoice ID, Employee ID, etc.

  -- Metadata
  metadata JSONB,
  created_at TIMESTAMP DEFAULT now(),

  CONSTRAINT fk_events_tenant FOREIGN KEY (tenant_id) REFERENCES core.companies(id) ON DELETE CASCADE
);

CREATE INDEX idx_events_subscription ON subscriptions.events(subscription_id);
CREATE INDEX idx_events_tenant ON subscriptions.events(tenant_id);
CREATE INDEX idx_events_created_at ON subscriptions.events(created_at);
CREATE INDEX idx_events_event_type ON subscriptions.events(event_type);
CREATE INDEX idx_events_billing_period ON subscriptions.events(subscription_id, created_at)
  WHERE created_at >= now() - INTERVAL '30 days';

-- ========================================
-- 4. CHARGE LOGS (audit trail)
-- ========================================

CREATE TABLE IF NOT EXISTS subscriptions.charge_logs (
  id TEXT PRIMARY KEY,
  subscription_id UUID NOT NULL REFERENCES subscriptions.subscriptions(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL,

  -- Charge details
  amount_cents INT NOT NULL,
  currency TEXT NOT NULL DEFAULT 'AED',
  gateway_code TEXT NOT NULL,

  -- Response tracking
  transaction_id TEXT, -- ID from gateway (Stripe charge ID, etc.)
  status TEXT NOT NULL CHECK (status IN ('attempted', 'succeeded', 'failed', 'retrying', 'dunning')),
  error_message TEXT,
  error_code TEXT,

  -- Retry tracking
  attempt_number INT NOT NULL DEFAULT 1,
  next_retry_date TIMESTAMP,

  -- Raw response from gateway (for debugging)
  raw JSONB,

  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now(),

  CONSTRAINT fk_charge_logs_tenant FOREIGN KEY (tenant_id) REFERENCES core.companies(id) ON DELETE CASCADE
);

CREATE INDEX idx_charge_logs_subscription ON subscriptions.charge_logs(subscription_id);
CREATE INDEX idx_charge_logs_tenant ON subscriptions.charge_logs(tenant_id);
CREATE INDEX idx_charge_logs_status ON subscriptions.charge_logs(status);
CREATE INDEX idx_charge_logs_created_at ON subscriptions.charge_logs(created_at);
CREATE INDEX idx_charge_logs_next_retry ON subscriptions.charge_logs(next_retry_date)
  WHERE status IN ('retrying', 'failed');

-- ========================================
-- 5. COMPANY PAYMENT SETTINGS
-- ========================================

CREATE TABLE IF NOT EXISTS subscriptions.company_payment_settings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL UNIQUE REFERENCES core.companies(id) ON DELETE CASCADE,

  -- Default gateway for this company
  payment_gateway_code TEXT NOT NULL,
  payment_gateway_mode TEXT NOT NULL CHECK (payment_gateway_mode IN ('test', 'live')),
  payment_gateway_api_key TEXT NOT NULL, -- Encrypted
  payment_gateway_api_secret TEXT, -- Encrypted, optional
  payment_gateway_custom_config JSONB,
  payment_gateway_customer_id TEXT,

  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_company_payment_settings_tenant ON subscriptions.company_payment_settings(tenant_id);

-- ========================================
-- 6. METERING RULES (define what counts as an event)
-- ========================================

CREATE TABLE IF NOT EXISTS subscriptions.event_definitions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  code TEXT NOT NULL UNIQUE,
  name TEXT NOT NULL,

  -- Which module generates this event
  module TEXT NOT NULL, -- 'invoicing', 'hr', 'inventory', etc.

  -- How to track it
  source_table TEXT, -- Table where events originate
  trigger_condition TEXT, -- SQL condition to detect event

  -- Display & categorization
  description TEXT,
  category TEXT, -- For dashboard grouping

  active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_event_definitions_code ON subscriptions.event_definitions(code);
CREATE INDEX idx_event_definitions_module ON subscriptions.event_definitions(module);

-- Pre-populate common events
INSERT INTO subscriptions.event_definitions (code, name, module, source_table, trigger_condition, category) VALUES
  ('invoice_created', 'Invoice Created', 'invoicing', 'core.invoices', 'status = ''draft''', 'Usage'),
  ('invoice_paid', 'Invoice Paid', 'invoicing', 'core.invoices', 'payment_status = ''paid''', 'Revenue'),
  ('employee_hired', 'Employee Hired', 'hr', 'core.employees', 'hire_date = CURRENT_DATE', 'HR'),
  ('inventory_transaction', 'Inventory Transaction', 'inventory', 'core.inventory_moves', 'quantity > 0', 'Operations'),
  ('report_generated', 'Report Generated', 'analytics', 'core.reports', 'TRUE', 'Usage'),
  ('compliance_check', 'Compliance Check Run', 'compliance', 'core.compliance_checks', 'TRUE', 'Operations')
ON CONFLICT (code) DO NOTHING;

-- ========================================
-- 7. RPC: Track Event (called from modules)
-- ========================================

CREATE OR REPLACE FUNCTION subscriptions.track_event(
  p_tenant_id UUID,
  p_event_type TEXT,
  p_quantity INT DEFAULT 1,
  p_module TEXT DEFAULT NULL,
  p_source_id TEXT DEFAULT NULL,
  p_metadata JSONB DEFAULT NULL
) RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_subscription_id UUID;
BEGIN
  -- Get active subscription for this tenant
  SELECT id INTO v_subscription_id FROM subscriptions.subscriptions
  WHERE tenant_id = p_tenant_id AND status = 'active'
  LIMIT 1;

  IF v_subscription_id IS NULL THEN
    -- No active subscription; silently ignore
    RETURN;
  END IF;

  -- Insert event
  INSERT INTO subscriptions.events (subscription_id, tenant_id, event_type, quantity, module, source_id, metadata)
  VALUES (v_subscription_id, p_tenant_id, p_event_type, p_quantity, p_module, p_source_id, p_metadata);
END $$;

REVOKE ALL ON FUNCTION subscriptions.track_event(uuid, text, int, text, text, jsonb) FROM PUBLIC, anon, authenticated;

-- ========================================
-- 8. RPC: Get Metering State (for dashboard)
-- ========================================

CREATE OR REPLACE FUNCTION subscriptions.get_metering_state(p_subscription_id UUID)
RETURNS TABLE (
  events_this_period INT,
  events_limit INT,
  base_fee NUMERIC,
  overage_charge NUMERIC,
  estimated_total NUMERIC,
  is_over_limit BOOLEAN,
  event_breakdown JSONB
) LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_tier subscriptions.tiers;
  v_total_events INT := 0;
  v_breakdown JSONB := '{}'::jsonb;
BEGIN
  -- Get tier
  SELECT t.* INTO v_tier FROM subscriptions.tiers t
  JOIN subscriptions.subscriptions s ON s.tier_id = t.id
  WHERE s.id = p_subscription_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Subscription not found';
  END IF;

  -- Count events this period
  SELECT
    COUNT(*)::INT,
    jsonb_object_agg(event_type, count(*))
  INTO v_total_events, v_breakdown
  FROM subscriptions.events
  WHERE subscription_id = p_subscription_id
  AND created_at >= (SELECT billing_period_start FROM subscriptions.subscriptions WHERE id = p_subscription_id)
  AND created_at < (SELECT billing_period_end FROM subscriptions.subscriptions WHERE id = p_subscription_id);

  RETURN QUERY SELECT
    v_total_events,
    v_tier.max_events,
    (v_tier.base_fee_cents / 100.0)::NUMERIC,
    CASE
      WHEN v_tier.max_events > 0 AND v_total_events > v_tier.max_events
      THEN ((v_total_events - v_tier.max_events) * v_tier.overage_fee_cents / 100.0)::NUMERIC
      ELSE 0::NUMERIC
    END,
    (v_tier.base_fee_cents / 100.0 +
     CASE
       WHEN v_tier.max_events > 0 AND v_total_events > v_tier.max_events
       THEN ((v_total_events - v_tier.max_events) * v_tier.overage_fee_cents / 100.0)::NUMERIC
       ELSE 0::NUMERIC
     END)::NUMERIC,
    v_tier.max_events > 0 AND v_total_events > v_tier.max_events,
    v_breakdown;
END $$;

REVOKE ALL ON FUNCTION subscriptions.get_metering_state(uuid) FROM PUBLIC, anon, authenticated;

-- ========================================
-- 9. RPC: Daily Charge Reconciliation (pg_cron job)
-- ========================================

CREATE OR REPLACE FUNCTION subscriptions.daily_charge_reconciliation()
RETURNS TABLE (
  subscription_id UUID,
  tenant_id UUID,
  total_events INT,
  total_charge NUMERIC,
  status TEXT
) LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  r RECORD;
  v_events INT;
  v_total_charge NUMERIC;
  v_base_fee NUMERIC;
  v_overage_charge NUMERIC;
BEGIN
  -- Find subscriptions that need charging
  FOR r IN
    SELECT
      s.id, s.tenant_id, s.last_charged_date, s.billing_cycle_days,
      t.base_fee_cents, t.max_events, t.overage_fee_cents
    FROM subscriptions.subscriptions s
    JOIN subscriptions.tiers t ON s.tier_id = t.id
    WHERE s.status = 'active'
    AND (s.last_charged_date IS NULL OR s.last_charged_date + MAKE_INTERVAL(days => s.billing_cycle_days) <= now())
  LOOP
    -- Count events in this billing period
    SELECT COUNT(*)::INT INTO v_events FROM subscriptions.events
    WHERE subscription_id = r.id
    AND created_at >= (SELECT billing_period_start FROM subscriptions.subscriptions WHERE id = r.id)
    AND created_at < (SELECT billing_period_end FROM subscriptions.subscriptions WHERE id = r.id);

    -- Calculate charges
    v_base_fee := (r.base_fee_cents / 100.0)::NUMERIC;
    v_overage_charge := 0;

    IF r.max_events > 0 AND v_events > r.max_events THEN
      v_overage_charge := ((v_events - r.max_events) * r.overage_fee_cents / 100.0)::NUMERIC;
    END IF;

    v_total_charge := v_base_fee + v_overage_charge;

    RETURN QUERY SELECT r.id, r.tenant_id, v_events, v_total_charge, 'ready_to_charge'::TEXT;
  END LOOP;
END $$;

REVOKE ALL ON FUNCTION subscriptions.daily_charge_reconciliation() FROM PUBLIC, anon, authenticated;

-- ========================================
-- 10. PERMISSIONS
-- ========================================

ALTER TABLE subscriptions.tiers ENABLE ROW LEVEL SECURITY;
ALTER TABLE subscriptions.subscriptions ENABLE ROW LEVEL SECURITY;
ALTER TABLE subscriptions.events ENABLE ROW LEVEL SECURITY;
ALTER TABLE subscriptions.charge_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE subscriptions.company_payment_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE subscriptions.event_definitions ENABLE ROW LEVEL SECURITY;

-- Allow companies to see their own data
CREATE POLICY tenant_isolation_subscriptions ON subscriptions.subscriptions
  FOR SELECT USING (tenant_id = auth.uid()::UUID OR EXISTS (
    SELECT 1 FROM core.company_users WHERE company_id = subscriptions.subscriptions.tenant_id
    AND user_id = auth.uid()
  ));

CREATE POLICY tenant_isolation_events ON subscriptions.events
  FOR SELECT USING (tenant_id = auth.uid()::UUID OR EXISTS (
    SELECT 1 FROM core.company_users WHERE company_id = subscriptions.events.tenant_id
    AND user_id = auth.uid()
  ));

CREATE POLICY tenant_isolation_charge_logs ON subscriptions.charge_logs
  FOR SELECT USING (tenant_id = auth.uid()::UUID OR EXISTS (
    SELECT 1 FROM core.company_users WHERE company_id = subscriptions.charge_logs.tenant_id
    AND user_id = auth.uid()
  ));

CREATE POLICY tenant_isolation_payment_settings ON subscriptions.company_payment_settings
  FOR SELECT USING (tenant_id = auth.uid()::UUID OR EXISTS (
    SELECT 1 FROM core.company_users WHERE company_id = subscriptions.company_payment_settings.tenant_id
    AND user_id = auth.uid()
  ));

-- Public read for event definitions
CREATE POLICY public_read_event_definitions ON subscriptions.event_definitions
  FOR SELECT USING (true);

REVOKE ALL ON subscriptions.tiers FROM PUBLIC, anon, authenticated;
REVOKE ALL ON subscriptions.subscriptions FROM PUBLIC, anon, authenticated;
REVOKE ALL ON subscriptions.events FROM PUBLIC, anon, authenticated;
REVOKE ALL ON subscriptions.charge_logs FROM PUBLIC, anon, authenticated;
REVOKE ALL ON subscriptions.company_payment_settings FROM PUBLIC, anon, authenticated;
REVOKE ALL ON subscriptions.event_definitions FROM PUBLIC, anon, authenticated;

GRANT SELECT ON subscriptions.tiers TO authenticated;
GRANT SELECT ON subscriptions.event_definitions TO authenticated;

-- ========================================
-- 11. Create subscription schema if needed
-- ========================================

CREATE SCHEMA IF NOT EXISTS subscriptions;
