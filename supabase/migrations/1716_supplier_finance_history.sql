-- Phase 3: Supplier Finance History
-- Migration 1716: Create supply_chain.supplier_finance_records for performance tracking
-- Tracks supplier credit history, payment behavior, and financing eligibility
-- Applied: 2026-11-26

CREATE TABLE IF NOT EXISTS supply_chain.supplier_finance_records (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  network_id uuid NOT NULL REFERENCES supply_chain.networks(id) ON DELETE CASCADE,
  supplier_id uuid NOT NULL REFERENCES crm.companies(id) ON DELETE CASCADE,

  -- Performance metrics
  total_invoices_financed integer DEFAULT 0,
  total_amount_financed money DEFAULT 0,

  -- Payment behavior
  total_on_time_payments integer DEFAULT 0,
  total_late_payments integer DEFAULT 0,
  total_defaults integer DEFAULT 0,

  -- Payment timing stats
  avg_payment_days numeric(10,2) DEFAULT 0,
  median_payment_days numeric(10,2) DEFAULT 0,
  max_payment_days integer DEFAULT 0,

  -- Credit metrics
  credit_score numeric(5,2) DEFAULT 100,
  default_risk_level text DEFAULT 'low' CHECK (default_risk_level IN ('low', 'medium', 'high', 'critical')),

  -- Working capital impact
  avg_time_saved_days numeric(10,2) DEFAULT 0,
  total_cash_accelerated money DEFAULT 0,

  -- Discount history
  avg_discount_rate numeric(5,2) DEFAULT 0,
  total_discounts_received money DEFAULT 0,

  -- Financing capacity
  current_credit_limit money DEFAULT 0,
  recommended_credit_limit money DEFAULT 0,
  credit_utilization_rate numeric(5,2) DEFAULT 0,

  -- Status
  financing_status text DEFAULT 'active' CHECK (financing_status IN ('active', 'suspended', 'approved_waiting', 'denied')),
  last_financing_date date,

  -- Metadata
  metadata jsonb DEFAULT '{}'::jsonb,

  -- Timestamps
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  UNIQUE(tenant_id, network_id, supplier_id)
);

CREATE INDEX idx_supplier_finance_tenant ON supply_chain.supplier_finance_records(tenant_id);
CREATE INDEX idx_supplier_finance_network ON supply_chain.supplier_finance_records(network_id);
CREATE INDEX idx_supplier_finance_supplier ON supply_chain.supplier_finance_records(supplier_id);
CREATE INDEX idx_supplier_finance_score ON supply_chain.supplier_finance_records(credit_score);
CREATE INDEX idx_supplier_finance_risk ON supply_chain.supplier_finance_records(default_risk_level);

-- Trigger to update updated_at
CREATE OR REPLACE FUNCTION supply_chain.update_supplier_finance_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER supplier_finance_update_timestamp
BEFORE UPDATE ON supply_chain.supplier_finance_records
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_supplier_finance_timestamp();

-- Function to calculate supplier credit score
CREATE OR REPLACE FUNCTION supply_chain.calculate_credit_score(
  p_on_time_rate numeric,
  p_avg_payment_days numeric,
  p_total_defaults integer,
  p_utilization_rate numeric
)
RETURNS numeric AS $$
DECLARE
  v_score numeric := 100;
BEGIN
  -- Start with 100 and deduct for negative factors

  -- Payment punctuality (40 points max)
  v_score := v_score - ((100 - p_on_time_rate) / 100 * 40);

  -- Payment speed (30 points max)
  IF p_avg_payment_days > 60 THEN
    v_score := v_score - ((p_avg_payment_days - 60) / 30 * 30);
  END IF;

  -- Default history (20 points max)
  v_score := v_score - (p_total_defaults * 5);

  -- Credit utilization (10 points max)
  IF p_utilization_rate > 90 THEN
    v_score := v_score - 10;
  ELSIF p_utilization_rate > 70 THEN
    v_score := v_score - 5;
  END IF;

  -- Ensure score stays within 0-100
  v_score := GREATEST(0, LEAST(100, v_score));

  RETURN v_score;
END;
$$ LANGUAGE plpgsql;

-- Function to recommend credit limit based on performance
CREATE OR REPLACE FUNCTION supply_chain.recommend_credit_limit(
  p_supplier_id uuid,
  p_base_limit money DEFAULT 100000
)
RETURNS money AS $$
DECLARE
  v_record RECORD;
  v_recommended money := p_base_limit;
BEGIN
  SELECT * INTO v_record FROM supply_chain.supplier_finance_records
  WHERE supplier_id = p_supplier_id LIMIT 1;

  IF v_record IS NULL THEN
    RETURN v_recommended;
  END IF;

  -- Adjust based on credit score
  v_recommended := p_base_limit * (v_record.credit_score / 100);

  -- Increase if strong payment history
  IF v_record.total_on_time_payments > 10 AND v_record.total_defaults = 0 THEN
    v_recommended := v_recommended * 1.5;
  END IF;

  -- Decrease if risky
  IF v_record.default_risk_level = 'high' THEN
    v_recommended := v_recommended * 0.75;
  ELSIF v_record.default_risk_level = 'critical' THEN
    v_recommended := v_recommended * 0.5;
  END IF;

  RETURN v_recommended;
END;
$$ LANGUAGE plpgsql;

-- Function to determine risk level based on metrics
CREATE OR REPLACE FUNCTION supply_chain.determine_risk_level(
  p_credit_score numeric,
  p_total_defaults integer,
  p_late_rate numeric
)
RETURNS text AS $$
BEGIN
  IF p_credit_score < 40 OR p_total_defaults > 2 THEN
    RETURN 'critical';
  ELSIF p_credit_score < 60 OR p_total_defaults > 1 OR p_late_rate > 50 THEN
    RETURN 'high';
  ELSIF p_credit_score < 80 OR p_late_rate > 30 THEN
    RETURN 'medium';
  ELSE
    RETURN 'low';
  END IF;
END;
$$ LANGUAGE plpgsql;

-- Function to get supplier performance summary
CREATE OR REPLACE FUNCTION supply_chain.get_supplier_performance(p_supplier_id uuid)
RETURNS TABLE(
  supplier_id uuid,
  credit_score numeric,
  risk_level text,
  total_invoices_financed integer,
  on_time_payment_rate numeric,
  avg_days_to_payment numeric,
  total_cash_accelerated money,
  recommended_credit_limit money
) AS $$
DECLARE
  v_record RECORD;
  v_on_time_rate numeric;
  v_recommended_limit money;
BEGIN
  SELECT * INTO v_record FROM supply_chain.supplier_finance_records
  WHERE supplier_id = p_supplier_id LIMIT 1;

  IF v_record IS NULL THEN
    RETURN;
  END IF;

  v_on_time_rate := CASE WHEN v_record.total_invoices_financed = 0 THEN 0
    ELSE (v_record.total_on_time_payments / v_record.total_invoices_financed) * 100
  END;

  v_recommended_limit := supply_chain.recommend_credit_limit(p_supplier_id);

  RETURN QUERY SELECT
    p_supplier_id,
    v_record.credit_score,
    v_record.default_risk_level,
    v_record.total_invoices_financed,
    v_on_time_rate,
    v_record.avg_payment_days,
    v_record.total_cash_accelerated,
    v_recommended_limit;
END;
$$ LANGUAGE plpgsql;

-- RLS Policies
ALTER TABLE supply_chain.supplier_finance_records ENABLE ROW LEVEL SECURITY;

CREATE POLICY supplier_finance_view ON supply_chain.supplier_finance_records FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid()));

CREATE POLICY supplier_finance_insert ON supply_chain.supplier_finance_records FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

CREATE POLICY supplier_finance_update ON supply_chain.supplier_finance_records FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

CREATE POLICY supplier_finance_delete ON supply_chain.supplier_finance_records FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner')));

-- Grant permissions
GRANT SELECT ON supply_chain.supplier_finance_records TO authenticated;
GRANT INSERT, UPDATE, DELETE ON supply_chain.supplier_finance_records TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.calculate_credit_score TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.recommend_credit_limit TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.determine_risk_level TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.get_supplier_performance TO authenticated;
