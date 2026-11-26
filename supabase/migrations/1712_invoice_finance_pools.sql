-- Phase 3: Invoice Financing Pools
-- Migration 1712: Create supply_chain.invoice_finance_pools for financing operations
-- Manages financing capital, discount rates, and pool utilization
-- Applied: 2026-11-26

CREATE TABLE IF NOT EXISTS supply_chain.invoice_finance_pools (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  network_id uuid NOT NULL REFERENCES supply_chain.networks(id) ON DELETE CASCADE,
  buyer_id uuid NOT NULL REFERENCES crm.companies(id) ON DELETE CASCADE,

  -- Pool configuration
  name text NOT NULL,
  description text,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'paused', 'closed', 'suspended')),

  -- Financing capacity
  total_capacity money NOT NULL,
  available_balance money NOT NULL,
  allocated_balance money DEFAULT 0,
  utilized_balance money DEFAULT 0,

  -- Discount rates (1-2% typical)
  base_discount_rate numeric(5,2) NOT NULL DEFAULT 1.5,
  min_discount_rate numeric(5,2) DEFAULT 1.0,
  max_discount_rate numeric(5,2) DEFAULT 2.0,

  -- Terms
  min_invoice_amount money DEFAULT 1000,
  max_invoice_amount money,
  min_days_to_maturity integer DEFAULT 7,
  max_days_to_maturity integer DEFAULT 90,

  -- Performance tracking
  total_financed money DEFAULT 0,
  total_paid_back money DEFAULT 0,
  default_count integer DEFAULT 0,
  default_rate numeric(5,2) DEFAULT 0,

  -- Operational dates
  start_date date NOT NULL DEFAULT current_date,
  end_date date,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  UNIQUE(tenant_id, network_id, name),
  CONSTRAINT valid_capacity CHECK (total_capacity > 0 AND available_balance >= 0 AND available_balance <= total_capacity)
);

CREATE INDEX idx_finance_pools_tenant ON supply_chain.invoice_finance_pools(tenant_id);
CREATE INDEX idx_finance_pools_network ON supply_chain.invoice_finance_pools(network_id);
CREATE INDEX idx_finance_pools_buyer ON supply_chain.invoice_finance_pools(buyer_id);
CREATE INDEX idx_finance_pools_status ON supply_chain.invoice_finance_pools(status);
CREATE INDEX idx_finance_pools_created ON supply_chain.invoice_finance_pools(created_at);

-- Trigger to update updated_at
CREATE OR REPLACE FUNCTION supply_chain.update_finance_pools_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER finance_pools_update_timestamp
BEFORE UPDATE ON supply_chain.invoice_finance_pools
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_finance_pools_timestamp();

-- Function to check pool health
CREATE OR REPLACE FUNCTION supply_chain.check_pool_health(p_pool_id uuid)
RETURNS TABLE(
  pool_id uuid,
  utilization_rate numeric,
  default_rate numeric,
  health_status text
) AS $$
DECLARE
  v_pool RECORD;
  v_utilization numeric;
  v_health text;
BEGIN
  SELECT * INTO v_pool FROM supply_chain.invoice_finance_pools WHERE id = p_pool_id;

  IF v_pool IS NULL THEN
    RETURN;
  END IF;

  v_utilization := CASE WHEN v_pool.total_capacity = 0 THEN 0
    ELSE (v_pool.utilized_balance / v_pool.total_capacity) * 100
  END;

  v_health := CASE
    WHEN v_pool.default_rate > 5 THEN 'critical'
    WHEN v_pool.default_rate > 2 THEN 'warning'
    WHEN v_utilization > 90 THEN 'strained'
    WHEN v_utilization > 70 THEN 'healthy'
    ELSE 'excellent'
  END;

  RETURN QUERY SELECT p_pool_id, v_utilization, v_pool.default_rate, v_health;
END;
$$ LANGUAGE plpgsql;

-- RLS Policies
ALTER TABLE supply_chain.invoice_finance_pools ENABLE ROW LEVEL SECURITY;

CREATE POLICY pools_view ON supply_chain.invoice_finance_pools FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid()));

CREATE POLICY pools_insert ON supply_chain.invoice_finance_pools FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

CREATE POLICY pools_update ON supply_chain.invoice_finance_pools FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

CREATE POLICY pools_delete ON supply_chain.invoice_finance_pools FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner')));

-- Grant permissions
GRANT SELECT ON supply_chain.invoice_finance_pools TO authenticated;
GRANT INSERT, UPDATE, DELETE ON supply_chain.invoice_finance_pools TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.check_pool_health TO authenticated;
