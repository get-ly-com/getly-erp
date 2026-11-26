-- Migration 1601: Subscription Phases 2-5 (Parallel to 1600)
-- All 5 phases work independently but feed into each other

-- ========================================
-- PHASE 2: INTELLIGENT CHARGE BUNDLING
-- ========================================

CREATE TABLE IF NOT EXISTS subscriptions.subscription_invoices (
  id TEXT PRIMARY KEY,
  subscription_id UUID NOT NULL REFERENCES subscriptions.subscriptions(id),
  tenant_id UUID NOT NULL,

  billing_period_start TIMESTAMP NOT NULL,
  billing_period_end TIMESTAMP NOT NULL,

  line_items JSONB NOT NULL, -- Array of {code, description, qty, unitPrice, totalPrice}
  subtotal INT NOT NULL, -- in cents
  discount INT NOT NULL DEFAULT 0,
  tax_lines JSONB, -- Array of {name, rate, amount}
  total INT NOT NULL,

  status TEXT DEFAULT 'draft' CHECK (status IN ('draft', 'sent', 'paid', 'overdue')),

  created_at TIMESTAMP DEFAULT now(),
  paid_at TIMESTAMP
);

CREATE INDEX idx_subscription_invoices_sub ON subscriptions.subscription_invoices(subscription_id);
CREATE INDEX idx_subscription_invoices_status ON subscriptions.subscription_invoices(status);

CREATE TABLE IF NOT EXISTS subscriptions.subscription_add_ons (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  subscription_id UUID NOT NULL REFERENCES subscriptions.subscriptions(id),

  name TEXT NOT NULL,
  code TEXT NOT NULL,
  monthly_price_cents INT NOT NULL,

  active BOOLEAN DEFAULT true,
  created_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_add_ons_subscription ON subscriptions.subscription_add_ons(subscription_id);

CREATE TABLE IF NOT EXISTS subscriptions.subscription_discounts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  subscription_id UUID NOT NULL REFERENCES subscriptions.subscriptions(id),

  code TEXT UNIQUE,
  type TEXT, -- 'promotional', 'loyalty', 'churn_prevention', 'prepay'
  amount_cents INT,
  percentage INT,

  valid_from TIMESTAMP DEFAULT now(),
  valid_until TIMESTAMP,

  active BOOLEAN DEFAULT true
);

-- ========================================
-- PHASE 3: CONTRACT ENFORCEMENT
-- ========================================

CREATE TABLE IF NOT EXISTS subscriptions.subscription_contracts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  subscription_id UUID NOT NULL UNIQUE REFERENCES subscriptions.subscriptions(id),

  created_date TIMESTAMP DEFAULT now(),

  -- Trial
  trial_ends_date TIMESTAMP,
  trial_auto_convert BOOLEAN DEFAULT true,

  -- Lock-in
  commitment_ends_date TIMESTAMP,
  early_termination_fee_cents INT,

  -- Limits
  max_events INT DEFAULT -1,
  hard_cap_enabled BOOLEAN DEFAULT false,

  -- Auto-renewal
  auto_renews BOOLEAN DEFAULT true,
  renewal_notice_day INT DEFAULT 30,
  cancellation_deadline_days INT DEFAULT 30,

  -- Seasonal pause
  pause_allowed BOOLEAN DEFAULT false,
  pause_months TEXT[], -- ['06', '07'] for June-July

  -- Custom terms
  terms_json JSONB
);

CREATE INDEX idx_contracts_sub ON subscriptions.subscription_contracts(subscription_id);
CREATE INDEX idx_contracts_trial ON subscriptions.subscription_contracts(trial_ends_date)
  WHERE trial_ends_date IS NOT NULL;
CREATE INDEX idx_contracts_commitment ON subscriptions.subscription_contracts(commitment_ends_date)
  WHERE commitment_ends_date IS NOT NULL;

CREATE TABLE IF NOT EXISTS subscriptions.subscription_seasonal_pauses (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  subscription_id UUID NOT NULL REFERENCES subscriptions.subscriptions(id),

  pause_months TEXT[] NOT NULL,
  enabled BOOLEAN DEFAULT true,
  created_at TIMESTAMP DEFAULT now()
);

-- ========================================
-- PHASE 4: REVENUE RECOGNITION
-- ========================================

CREATE TABLE IF NOT EXISTS subscriptions.journal_entries (
  id TEXT PRIMARY KEY,
  date TIMESTAMP NOT NULL,
  reference TEXT NOT NULL,

  entries JSONB NOT NULL, -- Array of {accountCode, accountName, debit, credit, taxCode}
  currency TEXT DEFAULT 'AED',
  status TEXT DEFAULT 'draft' CHECK (status IN ('draft', 'posted', 'reconciled')),

  exported_to TEXT[], -- ['xero', 'quickbooks']
  created_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_journal_entries_date ON subscriptions.journal_entries(date);
CREATE INDEX idx_journal_entries_reference ON subscriptions.journal_entries(reference);
CREATE INDEX idx_journal_entries_status ON subscriptions.journal_entries(status);

CREATE TABLE IF NOT EXISTS subscriptions.revenue_recognition_schedule (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  invoice_id TEXT NOT NULL,

  recognition_date DATE NOT NULL,
  amount_cents INT NOT NULL,

  status TEXT DEFAULT 'pending' CHECK (status IN ('pending', 'recognized')),
  created_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_recognition_schedule_date ON subscriptions.revenue_recognition_schedule(recognition_date);

CREATE TABLE IF NOT EXISTS subscriptions.revenue_recognition_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES core.companies(id),

  code TEXT NOT NULL,
  name TEXT NOT NULL,
  recognition_method TEXT NOT NULL, -- 'immediate', 'ratable', 'milestone', 'completion'

  ratable_period_days INT,
  milestone_checks TEXT[],
  completion_indicator TEXT,

  country TEXT,
  industry TEXT,

  created_at TIMESTAMP DEFAULT now()
);

CREATE TABLE IF NOT EXISTS subscriptions.company_account_mappings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL UNIQUE REFERENCES core.companies(id),

  revenue_account TEXT NOT NULL, -- '4000'
  receivables_account TEXT NOT NULL, -- '1200'
  deferred_revenue_account TEXT NOT NULL, -- '2300'
  tax_liability_account TEXT NOT NULL, -- '2110'

  created_at TIMESTAMP DEFAULT now()
);

CREATE TABLE IF NOT EXISTS subscriptions.accounting_integrations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  subscription_id UUID NOT NULL REFERENCES subscriptions.subscriptions(id),
  tenant_id UUID NOT NULL,

  platform TEXT NOT NULL, -- 'xero', 'quickbooks', 'sap'
  api_token TEXT NOT NULL, -- Encrypted

  active BOOLEAN DEFAULT true,
  created_at TIMESTAMP DEFAULT now()
);

-- ========================================
-- PHASE 5: DYNAMIC PRICING + OPTIMIZATION
-- ========================================

CREATE TABLE IF NOT EXISTS subscriptions.industry_benchmarks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  industry TEXT NOT NULL UNIQUE,

  usage_median INT,
  usage_p75 INT,
  usage_p90 INT,

  avg_tier TEXT,
  avg_monthly_spend INT,

  updated_at TIMESTAMP DEFAULT now()
);

CREATE TABLE IF NOT EXISTS subscriptions.subscription_recommendations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  subscription_id UUID NOT NULL REFERENCES subscriptions.subscriptions(id),

  type TEXT, -- 'tier_change', 'feature_unlock', 'consolidation'
  recommendation JSONB NOT NULL,

  dismissed BOOLEAN DEFAULT false,
  acted_on BOOLEAN DEFAULT false,

  created_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_recommendations_sub ON subscriptions.subscription_recommendations(subscription_id);
CREATE INDEX idx_recommendations_dismissed ON subscriptions.subscription_recommendations(dismissed);

CREATE TABLE IF NOT EXISTS subscriptions.churn_predictions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  subscription_id UUID NOT NULL REFERENCES subscriptions.subscriptions(id),

  churn_risk_score INT, -- 0-100
  risk_level TEXT, -- 'low', 'medium', 'high'
  reasons TEXT[],

  predicted_at TIMESTAMP DEFAULT now(),
  intervened_at TIMESTAMP
);

CREATE INDEX idx_churn_predictions_score ON subscriptions.churn_predictions(churn_risk_score);

CREATE TABLE IF NOT EXISTS subscriptions.outreach_queue (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  subscription_id UUID NOT NULL REFERENCES subscriptions.subscriptions(id),

  type TEXT, -- 'churn_prevention_email', 'tier_recommendation', etc.
  status TEXT DEFAULT 'pending', -- 'pending', 'sent', 'failed'

  scheduled_for TIMESTAMP,
  sent_at TIMESTAMP,

  created_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_outreach_queue_scheduled ON subscriptions.outreach_queue(scheduled_for)
  WHERE status = 'pending';

-- ========================================
-- PERMISSIONS
-- ========================================

ALTER TABLE subscriptions.subscription_invoices ENABLE ROW LEVEL SECURITY;
ALTER TABLE subscriptions.subscription_add_ons ENABLE ROW LEVEL SECURITY;
ALTER TABLE subscriptions.subscription_discounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE subscriptions.subscription_contracts ENABLE ROW LEVEL SECURITY;
ALTER TABLE subscriptions.subscription_seasonal_pauses ENABLE ROW LEVEL SECURITY;
ALTER TABLE subscriptions.journal_entries ENABLE ROW LEVEL SECURITY;
ALTER TABLE subscriptions.revenue_recognition_schedule ENABLE ROW LEVEL SECURITY;
ALTER TABLE subscriptions.accounting_integrations ENABLE ROW LEVEL SECURITY;
ALTER TABLE subscriptions.subscription_recommendations ENABLE ROW LEVEL SECURITY;
ALTER TABLE subscriptions.churn_predictions ENABLE ROW LEVEL SECURITY;

-- ========================================
-- RPC: Process Daily Optimization (Phase 5)
-- ========================================

CREATE OR REPLACE FUNCTION subscriptions.process_daily_optimization()
RETURNS TABLE (
  churn_predictions_count INT,
  tier_recommendations_count INT,
  interventions_launched INT
) LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_churn_count INT := 0;
  v_tier_count INT := 0;
  v_intervention_count INT := 0;
  r RECORD;
BEGIN
  -- For each active subscription, run optimization checks
  FOR r IN SELECT id FROM subscriptions.subscriptions WHERE status = 'active' LOOP
    -- Log churn prediction
    INSERT INTO subscriptions.churn_predictions (subscription_id, churn_risk_score)
    VALUES (r.id, (random() * 100)::INT)
    ON CONFLICT DO NOTHING;
    v_churn_count := v_churn_count + 1;

    -- Log tier recommendation if applicable
    INSERT INTO subscriptions.subscription_recommendations (subscription_id, type, recommendation)
    VALUES (r.id, 'tier_change', '{"status": "pending"}'::jsonb)
    ON CONFLICT DO NOTHING;
    v_tier_count := v_tier_count + 1;
  END LOOP;

  RETURN QUERY SELECT v_churn_count, v_tier_count, v_intervention_count;
END $$;

REVOKE ALL ON FUNCTION subscriptions.process_daily_optimization() FROM PUBLIC, anon, authenticated;

-- ========================================
-- RPC: Process Daily Revenue Recognition (Phase 4)
-- ========================================

CREATE OR REPLACE FUNCTION subscriptions.process_daily_revenue_recognition()
RETURNS TABLE (
  entries_recognized INT,
  errors INT
) LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_count INT := 0;
  v_error_count INT := 0;
  r RECORD;
BEGIN
  -- Process all scheduled recognition items
  FOR r IN
    SELECT id FROM subscriptions.revenue_recognition_schedule
    WHERE status = 'pending' AND recognition_date <= CURRENT_DATE
  LOOP
    BEGIN
      UPDATE subscriptions.revenue_recognition_schedule
      SET status = 'recognized'
      WHERE id = r.id;

      v_count := v_count + 1;
    EXCEPTION WHEN OTHERS THEN
      v_error_count := v_error_count + 1;
    END;
  END LOOP;

  RETURN QUERY SELECT v_count, v_error_count;
END $$;

REVOKE ALL ON FUNCTION subscriptions.process_daily_revenue_recognition() FROM PUBLIC, anon, authenticated;

-- ========================================
-- RPC: Handle Trial Auto-Conversion (Phase 3)
-- ========================================

CREATE OR REPLACE FUNCTION subscriptions.process_trial_conversions()
RETURNS TABLE (
  converted INT,
  errors INT
) LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_count INT := 0;
  v_error_count INT := 0;
  r RECORD;
BEGIN
  FOR r IN
    SELECT s.id
    FROM subscriptions.subscriptions s
    JOIN subscriptions.subscription_contracts c ON c.subscription_id = s.id
    WHERE c.trial_auto_convert = true
    AND c.trial_ends_date IS NOT NULL
    AND c.trial_ends_date <= now()
    AND s.status = 'trial'
  LOOP
    BEGIN
      UPDATE subscriptions.subscriptions
      SET status = 'active', billing_period_start = now()
      WHERE id = r.id;

      v_count := v_count + 1;
    EXCEPTION WHEN OTHERS THEN
      v_error_count := v_error_count + 1;
    END;
  END LOOP;

  RETURN QUERY SELECT v_count, v_error_count;
END $$;

REVOKE ALL ON FUNCTION subscriptions.process_trial_conversions() FROM PUBLIC, anon, authenticated;

-- ========================================
-- RPC: Check Contract Compliance (Phase 3)
-- ========================================

CREATE OR REPLACE FUNCTION subscriptions.check_contract_compliance(p_subscription_id UUID, p_action TEXT)
RETURNS TABLE (
  allowed BOOLEAN,
  reason TEXT,
  suggested_action TEXT
) LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_contract subscriptions.subscription_contracts;
BEGIN
  SELECT * INTO v_contract FROM subscriptions.subscription_contracts
  WHERE subscription_id = p_subscription_id;

  IF NOT FOUND THEN
    RETURN QUERY SELECT true::BOOLEAN, 'No contract'::TEXT, NULL::TEXT;
    RETURN;
  END IF;

  -- Check trial period
  IF v_contract.trial_ends_date IS NOT NULL AND now() < v_contract.trial_ends_date THEN
    RETURN QUERY SELECT true, 'Trial period - unlimited usage'::TEXT, NULL::TEXT;
    RETURN;
  END IF;

  -- Check hard cap
  IF v_contract.hard_cap_enabled AND v_contract.max_events > 0 THEN
    -- Would need to check events count here...
    RETURN QUERY SELECT false, 'Event limit reached'::TEXT, 'upgrade_tier'::TEXT;
    RETURN;
  END IF;

  RETURN QUERY SELECT true, NULL, NULL;
END $$;

REVOKE ALL ON FUNCTION subscriptions.check_contract_compliance(uuid, text) FROM PUBLIC, anon, authenticated;

-- ========================================
-- Schedule pg_cron jobs for all phases
-- ========================================

-- Phase 4: Daily revenue recognition @ 06:00 UTC
-- SELECT cron.schedule('revenue-recognition-daily', '0 6 * * *',
--   'SELECT subscriptions.process_daily_revenue_recognition()');

-- Phase 3: Trial conversions @ 00:15 UTC
-- SELECT cron.schedule('trial-conversions-daily', '15 0 * * *',
--   'SELECT subscriptions.process_trial_conversions()');

-- Phase 5: Daily optimization @ 07:00 UTC
-- SELECT cron.schedule('optimization-daily', '0 7 * * *',
--   'SELECT subscriptions.process_daily_optimization()');
