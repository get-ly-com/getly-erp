-- Phase 10: Supply Chain Revenue Flywheel - Flywheel Metrics
-- Aggregated metrics showing revenue sources and their relationships

CREATE TABLE supply_chain.revenue_flywheel_metrics (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  network_id uuid NOT NULL REFERENCES supply_chain.networks(id) ON DELETE CASCADE,
  buyer_id uuid NOT NULL REFERENCES crm.companies(id) ON DELETE CASCADE,

  -- Time period
  metric_period date NOT NULL,
  period_type text NOT NULL DEFAULT 'monthly' CHECK (period_type IN ('daily', 'weekly', 'monthly', 'quarterly', 'annual')),

  -- Revenue aggregates by type
  total_procurement_fees numeric DEFAULT 0,
  total_financing_fees numeric DEFAULT 0,
  total_marketplace_fees numeric DEFAULT 0,
  total_tariff_savings numeric DEFAULT 0,
  total_logistics_savings numeric DEFAULT 0,
  total_revenue numeric DEFAULT 0,

  -- Volume metrics
  transaction_count integer DEFAULT 0,
  total_transaction_value numeric DEFAULT 0,
  average_transaction_value numeric DEFAULT 0,

  -- Fee metrics
  average_procurement_fee_pct numeric DEFAULT 0.5,
  average_financing_fee_pct numeric DEFAULT 1.5,
  average_marketplace_fee_pct numeric DEFAULT 2.5,

  -- Performance indicators
  revenue_growth_pct numeric,
  volume_growth_pct numeric,
  average_days_to_payment integer DEFAULT 0,

  -- Customer engagement
  active_suppliers integer DEFAULT 0,
  supply_chain_tier_depth integer DEFAULT 1,
  network_efficiency_score numeric CHECK (network_efficiency_score >= 0 AND network_efficiency_score <= 100),

  -- Status
  status text DEFAULT 'pending' CHECK (status IN ('pending', 'confirmed', 'finalized')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  metadata jsonb DEFAULT '{}'::jsonb,

  UNIQUE(tenant_id, network_id, buyer_id, metric_period, period_type)
);

CREATE INDEX idx_flywheel_tenant ON supply_chain.revenue_flywheel_metrics(tenant_id);
CREATE INDEX idx_flywheel_network ON supply_chain.revenue_flywheel_metrics(network_id);
CREATE INDEX idx_flywheel_buyer ON supply_chain.revenue_flywheel_metrics(buyer_id);
CREATE INDEX idx_flywheel_period ON supply_chain.revenue_flywheel_metrics(metric_period);
CREATE INDEX idx_flywheel_period_type ON supply_chain.revenue_flywheel_metrics(period_type);

CREATE OR REPLACE FUNCTION supply_chain.update_flywheel_metrics_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER flywheel_metrics_update_timestamp
BEFORE UPDATE ON supply_chain.revenue_flywheel_metrics
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_flywheel_metrics_timestamp();

-- Enable RLS
ALTER TABLE supply_chain.revenue_flywheel_metrics ENABLE ROW LEVEL SECURITY;

CREATE POLICY flywheel_metrics_tenant_isolation
  ON supply_chain.revenue_flywheel_metrics
  USING (tenant_id = auth.uid()::uuid)
  WITH CHECK (tenant_id = auth.uid()::uuid);
