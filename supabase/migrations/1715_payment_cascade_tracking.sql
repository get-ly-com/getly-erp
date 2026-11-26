-- Phase 3: Payment Cascade Tracking
-- Migration 1715: Create supply_chain.payment_cascades for multi-tier payment flow
-- Tracks the cascade of payments down through supplier tiers (2-day payment to all)
-- Applied: 2026-11-26

CREATE TABLE IF NOT EXISTS supply_chain.payment_cascades (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  network_id uuid NOT NULL REFERENCES supply_chain.networks(id) ON DELETE CASCADE,

  -- Root invoice that triggered cascade
  invoice_id uuid NOT NULL REFERENCES supply_chain.invoices(id) ON DELETE CASCADE,

  -- Cascade metadata
  cascade_name text NOT NULL,
  cascade_stage text NOT NULL, -- 'initiated', 'in_progress', 'completed', 'partial'
  initiated_at timestamptz NOT NULL DEFAULT now(),

  -- Tracking cascade through tiers
  total_tiers integer NOT NULL,
  completed_tiers integer DEFAULT 0,

  -- Financial impact
  total_cascade_amount money NOT NULL,
  total_discounts_applied money DEFAULT 0,
  total_time_saved_days integer DEFAULT 0, -- sum across all tiers
  total_cash_accelerated money DEFAULT 0,

  -- Performance
  success_rate numeric(5,2) DEFAULT 100,
  failed_payment_count integer DEFAULT 0,

  -- Timestamps
  expected_completion timestamptz,
  completed_at timestamptz,
  metadata jsonb DEFAULT '{}'::jsonb,

  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_payment_cascades_tenant ON supply_chain.payment_cascades(tenant_id);
CREATE INDEX idx_payment_cascades_network ON supply_chain.payment_cascades(network_id);
CREATE INDEX idx_payment_cascades_invoice ON supply_chain.payment_cascades(invoice_id);
CREATE INDEX idx_payment_cascades_stage ON supply_chain.payment_cascades(cascade_stage);
CREATE INDEX idx_payment_cascades_created ON supply_chain.payment_cascades(created_at);

-- Cascade tier tracking
CREATE TABLE IF NOT EXISTS supply_chain.cascade_tiers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  cascade_id uuid NOT NULL REFERENCES supply_chain.payment_cascades(id) ON DELETE CASCADE,

  -- Tier info
  tier_number integer NOT NULL,
  supplier_id uuid NOT NULL REFERENCES crm.companies(id) ON DELETE CASCADE,

  -- Payment schedule for this tier
  payment_schedule_id uuid REFERENCES supply_chain.payment_schedules(id) ON DELETE SET NULL,

  -- Amount and discount
  tier_amount money NOT NULL,
  discount_applied money DEFAULT 0,
  final_amount money NOT NULL,

  -- Timing
  original_due_date date NOT NULL,
  accelerated_due_date date NOT NULL,
  actual_payment_date date,

  -- Status
  status text NOT NULL DEFAULT 'pending' CHECK (status IN (
    'pending', 'approved', 'paid', 'failed', 'cancelled'
  )),

  -- Days saved
  days_saved integer,

  -- Metadata
  metadata jsonb DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_cascade_tiers_tenant ON supply_chain.cascade_tiers(tenant_id);
CREATE INDEX idx_cascade_tiers_cascade ON supply_chain.cascade_tiers(cascade_id);
CREATE INDEX idx_cascade_tiers_supplier ON supply_chain.cascade_tiers(supplier_id);
CREATE INDEX idx_cascade_tiers_status ON supply_chain.cascade_tiers(status);

-- Function to calculate cascade ROI
CREATE OR REPLACE FUNCTION supply_chain.calculate_cascade_roi(p_cascade_id uuid)
RETURNS TABLE(
  cascade_id uuid,
  total_amount money,
  total_discounts money,
  total_days_saved integer,
  estimated_working_capital_freed money,
  roi_percentage numeric
) AS $$
DECLARE
  v_cascade RECORD;
  v_total_amount money;
  v_total_discounts money;
  v_days_saved integer;
  v_working_capital money;
  v_roi numeric;
BEGIN
  SELECT * INTO v_cascade FROM supply_chain.payment_cascades WHERE id = p_cascade_id;

  IF v_cascade IS NULL THEN
    RETURN;
  END IF;

  v_total_amount := v_cascade.total_cascade_amount;
  v_total_discounts := v_cascade.total_discounts_applied;
  v_days_saved := v_cascade.total_time_saved_days;

  -- Estimate working capital freed: amount * (days_saved / 365)
  v_working_capital := v_total_amount * (v_days_saved::numeric / 365);

  -- ROI: (discount savings / total amount) * 100
  v_roi := CASE WHEN v_total_amount = 0 THEN 0
    ELSE (v_total_discounts / v_total_amount) * 100
  END;

  RETURN QUERY SELECT p_cascade_id, v_total_amount, v_total_discounts, v_days_saved, v_working_capital, v_roi;
END;
$$ LANGUAGE plpgsql;

-- Function to get cascade details with all tiers
CREATE OR REPLACE FUNCTION supply_chain.get_cascade_details(p_cascade_id uuid)
RETURNS TABLE(
  cascade_id uuid,
  cascade_stage text,
  total_tiers integer,
  total_amount money,
  total_discounts money,
  tiers jsonb
) AS $$
DECLARE
  v_cascade RECORD;
  v_tiers jsonb;
BEGIN
  SELECT * INTO v_cascade FROM supply_chain.payment_cascades WHERE id = p_cascade_id;

  IF v_cascade IS NULL THEN
    RETURN;
  END IF;

  SELECT jsonb_agg(
    jsonb_build_object(
      'tier_number', tier_number,
      'supplier_id', supplier_id,
      'amount', tier_amount,
      'discount', discount_applied,
      'final_amount', final_amount,
      'status', status,
      'days_saved', days_saved
    )
  ) INTO v_tiers
  FROM supply_chain.cascade_tiers
  WHERE cascade_id = p_cascade_id
  ORDER BY tier_number;

  RETURN QUERY SELECT p_cascade_id, v_cascade.cascade_stage, v_cascade.total_tiers,
    v_cascade.total_cascade_amount, v_cascade.total_discounts_applied, v_tiers;
END;
$$ LANGUAGE plpgsql;

-- RLS Policies
ALTER TABLE supply_chain.payment_cascades ENABLE ROW LEVEL SECURITY;

CREATE POLICY payment_cascades_view ON supply_chain.payment_cascades FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid()));

CREATE POLICY payment_cascades_insert ON supply_chain.payment_cascades FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

CREATE POLICY payment_cascades_update ON supply_chain.payment_cascades FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

CREATE POLICY payment_cascades_delete ON supply_chain.payment_cascades FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner')));

ALTER TABLE supply_chain.cascade_tiers ENABLE ROW LEVEL SECURITY;

CREATE POLICY cascade_tiers_view ON supply_chain.cascade_tiers FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid()));

CREATE POLICY cascade_tiers_insert ON supply_chain.cascade_tiers FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

CREATE POLICY cascade_tiers_update ON supply_chain.cascade_tiers FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

CREATE POLICY cascade_tiers_delete ON supply_chain.cascade_tiers FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner')));

-- Grant permissions
GRANT SELECT ON supply_chain.payment_cascades TO authenticated;
GRANT INSERT, UPDATE, DELETE ON supply_chain.payment_cascades TO authenticated;
GRANT SELECT ON supply_chain.cascade_tiers TO authenticated;
GRANT INSERT, UPDATE, DELETE ON supply_chain.cascade_tiers TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.calculate_cascade_roi TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.get_cascade_details TO authenticated;
