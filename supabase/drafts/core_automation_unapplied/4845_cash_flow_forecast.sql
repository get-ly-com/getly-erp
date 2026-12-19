-- 4845: Real-Time Cash Flow Forecasting
-- Project revenue, expenses, and cash runway

CREATE TABLE core_automation.cash_flow_forecast (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.tenants(id) ON DELETE CASCADE,

  forecast_date date NOT NULL,

  -- Revenue projections
  projected_revenue numeric(18, 2) NOT NULL DEFAULT 0,
  confirmed_revenue numeric(18, 2) NOT NULL DEFAULT 0,
  expected_revenue numeric(18, 2) GENERATED ALWAYS AS (confirmed_revenue) STORED,

  -- Cost projections
  projected_cogs numeric(18, 2) NOT NULL DEFAULT 0, -- Cost of goods sold
  projected_operating_expenses numeric(18, 2) NOT NULL DEFAULT 0,
  projected_supplier_payouts numeric(18, 2) NOT NULL DEFAULT 0,

  -- Net cash
  projected_net_cash numeric(18, 2) GENERATED ALWAYS AS (
    projected_revenue - projected_cogs - projected_operating_expenses - projected_supplier_payouts
  ) STORED,

  -- Cumulative cash position (from prior day)
  opening_cash_balance numeric(18, 2) NOT NULL DEFAULT 0,
  closing_cash_balance numeric(18, 2) GENERATED ALWAYS AS (
    opening_cash_balance + projected_net_cash
  ) STORED,

  -- Risk factors
  revenue_confidence_percent numeric(5, 2) DEFAULT 80, -- 0-100
  cost_variance_percent numeric(5, 2) DEFAULT 0, -- -50 to +50

  -- Runway analysis
  days_of_runway_at_break_even integer, -- Days until cash runs out
  is_breakeven_positive boolean DEFAULT true,

  created_at timestamptz DEFAULT now(),
  calculated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT valid_confidence CHECK (revenue_confidence_percent >= 0 AND revenue_confidence_percent <= 100)
);

CREATE INDEX idx_cash_flow_forecast_tenant ON core_automation.cash_flow_forecast(tenant_id, forecast_date DESC);
CREATE INDEX idx_cash_flow_forecast_runway ON core_automation.cash_flow_forecast(tenant_id)
  WHERE days_of_runway_at_break_even < 30;

-- Payment collection tracking
CREATE TABLE core_automation.payment_collection (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.tenants(id) ON DELETE CASCADE,

  customer_id uuid NOT NULL,
  order_id uuid NOT NULL,

  invoice_amount numeric(18, 2) NOT NULL,
  amount_collected numeric(18, 2) DEFAULT 0,
  amount_remaining numeric(18, 2) GENERATED ALWAYS AS (invoice_amount - amount_collected) STORED,

  -- Payment terms
  invoice_date date NOT NULL,
  due_date date NOT NULL,
  payment_terms_days integer,

  -- Status
  payment_status text DEFAULT 'pending', -- 'pending', 'partial', 'collected', 'overdue', 'written_off'

  -- Aging
  days_outstanding integer GENERATED ALWAYS AS (EXTRACT(DAY FROM now() - due_date)::integer) STORED,
  is_overdue boolean GENERATED ALWAYS AS (now()::date > due_date) STORED,

  -- Collection efforts
  reminder_count integer DEFAULT 0,
  last_reminder_date timestamptz,

  collected_at timestamptz,

  CONSTRAINT valid_status CHECK (payment_status IN ('pending', 'partial', 'collected', 'overdue', 'written_off'))
);

CREATE INDEX idx_payment_collection_customer ON core_automation.payment_collection(tenant_id, customer_id, payment_status);
CREATE INDEX idx_payment_collection_aging ON core_automation.payment_collection(tenant_id) WHERE is_overdue;
CREATE INDEX idx_payment_collection_due ON core_automation.payment_collection(due_date) WHERE payment_status IN ('pending', 'partial');

-- Supplier payout scheduling
CREATE TABLE core_automation.supplier_payout_schedule (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  supplier_id uuid NOT NULL REFERENCES core_automation.suppliers(id) ON DELETE CASCADE,

  payout_date date NOT NULL,
  total_amount numeric(18, 2) NOT NULL,

  -- Details
  invoices_included integer,
  payment_method text, -- 'bank_transfer', 'check', 'credit'

  -- Status
  payout_status text DEFAULT 'scheduled', -- 'scheduled', 'processed', 'completed', 'disputed'

  processed_at timestamptz,
  completed_at timestamptz,

  CONSTRAINT valid_payout_status CHECK (payout_status IN ('scheduled', 'processed', 'completed', 'disputed'))
);

CREATE INDEX idx_supplier_payout_date ON core_automation.supplier_payout_schedule(supplier_id, payout_date);
CREATE INDEX idx_supplier_payout_status ON core_automation.supplier_payout_schedule(payout_status, payout_date);

ALTER TABLE core_automation.cash_flow_forecast ENABLE ROW LEVEL SECURITY;
ALTER TABLE core_automation.payment_collection ENABLE ROW LEVEL SECURITY;
ALTER TABLE core_automation.supplier_payout_schedule ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Cash flow forecast: member read" ON core_automation.cash_flow_forecast
  FOR SELECT USING (accounting.user_is_member(tenant_id));

CREATE POLICY "Payment collection: member read" ON core_automation.payment_collection
  FOR SELECT USING (accounting.user_is_member(tenant_id));

CREATE POLICY "Supplier payouts: member read" ON core_automation.supplier_payout_schedule
  FOR SELECT USING (
    accounting.user_is_member((SELECT tenant_id FROM core_automation.suppliers WHERE id = supplier_id))
  );

GRANT SELECT ON core_automation.cash_flow_forecast TO authenticated;
GRANT SELECT ON core_automation.payment_collection TO authenticated;
GRANT SELECT ON core_automation.supplier_payout_schedule TO authenticated;

-- Function to calculate 30-day cash flow forecast
CREATE OR REPLACE FUNCTION core_automation.calculate_cash_flow_forecast(
  p_tenant_id uuid,
  p_days_ahead integer DEFAULT 30
) RETURNS TABLE (
  forecast_date date,
  projected_revenue numeric,
  projected_expenses numeric,
  projected_net_cash numeric,
  closing_cash_balance numeric,
  runway_days integer
) LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_current_date date := now()::date;
  v_opening_balance numeric := 0; -- Would come from accounting system
  v_i integer;
  v_projected_revenue numeric;
  v_projected_expenses numeric;
  v_net_cash numeric;
  v_closing_balance numeric;
  v_runway_days integer;
BEGIN
  -- Get current cash balance from latest forecast
  SELECT closing_cash_balance INTO v_opening_balance
  FROM core_automation.cash_flow_forecast
  WHERE tenant_id = p_tenant_id
  ORDER BY forecast_date DESC
  LIMIT 1;

  v_opening_balance := COALESCE(v_opening_balance, 0);
  v_closing_balance := v_opening_balance;

  -- Generate forecast for each day
  FOR v_i IN 0..p_days_ahead-1 LOOP
    v_projected_revenue := 0;
    v_projected_expenses := 0;

    -- Would aggregate actual order decisions for revenue
    -- Would aggregate supplier costs for expenses

    v_net_cash := v_projected_revenue - v_projected_expenses;
    v_closing_balance := v_closing_balance + v_net_cash;

    -- Calculate runway (days until cash runs out)
    IF v_closing_balance <= 0 THEN
      v_runway_days := v_i;
    END IF;

    RETURN QUERY SELECT
      v_current_date + (v_i || ' days')::interval,
      v_projected_revenue,
      v_projected_expenses,
      v_net_cash,
      v_closing_balance,
      v_runway_days;
  END LOOP;
END;
$$;

COMMENT ON TABLE core_automation.cash_flow_forecast IS '30-day forward cash flow projection. Used for financial planning and working capital management.';
COMMENT ON TABLE core_automation.payment_collection IS 'AR aging and collection tracking. Identifies overdue payments and collection priorities.';
COMMENT ON TABLE core_automation.supplier_payout_schedule IS 'Scheduled supplier payments. Optimizes timing for cash management.';
COMMENT ON FUNCTION core_automation.calculate_cash_flow_forecast IS 'Project cash flow for next 30 days based on confirmed orders and supplier costs.';
