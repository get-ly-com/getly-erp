-- Phase 3: Payment Schedule & Cascade
-- Migration 1713: Create supply_chain.payment_schedules for automated cascade payments
-- Tracks payment obligations down the supply chain tier by tier
-- Applied: 2026-11-26

CREATE TABLE IF NOT EXISTS supply_chain.payment_schedules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  network_id uuid NOT NULL REFERENCES supply_chain.networks(id) ON DELETE CASCADE,
  invoice_id uuid NOT NULL REFERENCES supply_chain.invoices(id) ON DELETE CASCADE,

  -- Payment cascade info
  tier_level integer NOT NULL,
  current_supplier_id uuid NOT NULL REFERENCES crm.companies(id) ON DELETE CASCADE,
  next_supplier_id uuid REFERENCES crm.companies(id) ON DELETE SET NULL,

  -- Payment terms
  original_due_date date NOT NULL,
  accelerated_due_date date NOT NULL, -- 2 days vs 60 days
  actual_payment_date date,

  -- Amounts
  total_amount money NOT NULL,
  discount_amount money DEFAULT 0,
  final_amount money NOT NULL, -- amount after discount
  paid_amount money DEFAULT 0,
  remaining_amount money NOT NULL,

  -- Status
  status text NOT NULL DEFAULT 'pending' CHECK (status IN (
    'pending', 'scheduled', 'processing', 'completed', 'failed', 'disputed', 'cancelled'
  )),

  -- Payment method
  payment_method text,
  payment_reference text,

  -- Cascade tracking
  cascade_stage text, -- 'buyer_to_tier1', 'tier1_to_tier2', etc.
  cascade_triggered_at timestamptz,
  cascade_completed_at timestamptz,

  -- Metadata
  metadata jsonb DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  UNIQUE(tenant_id, invoice_id, tier_level),
  CONSTRAINT valid_amounts CHECK (total_amount > 0 AND final_amount > 0 AND remaining_amount >= 0)
);

CREATE INDEX idx_payment_schedule_tenant ON supply_chain.payment_schedules(tenant_id);
CREATE INDEX idx_payment_schedule_network ON supply_chain.payment_schedules(network_id);
CREATE INDEX idx_payment_schedule_invoice ON supply_chain.payment_schedules(invoice_id);
CREATE INDEX idx_payment_schedule_supplier ON supply_chain.payment_schedules(current_supplier_id);
CREATE INDEX idx_payment_schedule_status ON supply_chain.payment_schedules(status);
CREATE INDEX idx_payment_schedule_due_date ON supply_chain.payment_schedules(accelerated_due_date);
CREATE INDEX idx_payment_schedule_tier ON supply_chain.payment_schedules(tier_level);

-- Trigger to update updated_at
CREATE OR REPLACE FUNCTION supply_chain.update_payment_schedule_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  NEW.remaining_amount := NEW.final_amount - NEW.paid_amount;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER payment_schedule_update_timestamp
BEFORE UPDATE ON supply_chain.payment_schedules
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_payment_schedule_timestamp();

-- Function to calculate days saved vs original terms
CREATE OR REPLACE FUNCTION supply_chain.calculate_days_saved(p_schedule_id uuid)
RETURNS TABLE(
  schedule_id uuid,
  original_days_to_payment integer,
  accelerated_days_to_payment integer,
  days_saved integer
) AS $$
DECLARE
  v_schedule RECORD;
  v_original_days integer;
  v_accelerated_days integer;
BEGIN
  SELECT * INTO v_schedule FROM supply_chain.payment_schedules WHERE id = p_schedule_id;

  IF v_schedule IS NULL THEN
    RETURN;
  END IF;

  v_original_days := v_schedule.original_due_date - current_date;
  v_accelerated_days := v_schedule.accelerated_due_date - current_date;

  RETURN QUERY SELECT p_schedule_id, v_original_days, v_accelerated_days, (v_original_days - v_accelerated_days);
END;
$$ LANGUAGE plpgsql;

-- RLS Policies
ALTER TABLE supply_chain.payment_schedules ENABLE ROW LEVEL SECURITY;

CREATE POLICY payment_schedules_view ON supply_chain.payment_schedules FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid()));

CREATE POLICY payment_schedules_insert ON supply_chain.payment_schedules FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

CREATE POLICY payment_schedules_update ON supply_chain.payment_schedules FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

CREATE POLICY payment_schedules_delete ON supply_chain.payment_schedules FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner')));

-- Grant permissions
GRANT SELECT ON supply_chain.payment_schedules TO authenticated;
GRANT INSERT, UPDATE, DELETE ON supply_chain.payment_schedules TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.calculate_days_saved TO authenticated;
