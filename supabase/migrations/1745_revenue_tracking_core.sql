-- Phase 10: Supply Chain Revenue Flywheel - Core Revenue Tracking
-- Tracks all revenue sources from supply chain operations

CREATE TABLE supply_chain.revenue_tracking_by_type (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  network_id uuid NOT NULL REFERENCES supply_chain.networks(id) ON DELETE CASCADE,
  transaction_id uuid NOT NULL REFERENCES supply_chain.transactions(id) ON DELETE CASCADE,
  buyer_id uuid NOT NULL REFERENCES crm.companies(id) ON DELETE CASCADE,
  revenue_type text NOT NULL CHECK (revenue_type IN ('procurement_fee', 'financing_fee', 'marketplace_fee', 'tariff_savings', 'logistics_savings')),

  -- Revenue calculation fields
  base_transaction_amount numeric NOT NULL,
  fee_percentage numeric NOT NULL CHECK (fee_percentage >= 0 AND fee_percentage <= 100),
  revenue_amount numeric NOT NULL CHECK (revenue_amount >= 0),
  currency text DEFAULT 'USD',
  exchange_rate numeric DEFAULT 1.0,
  revenue_in_home_currency numeric,

  -- Context fields
  supplier_node_id uuid REFERENCES supply_chain.nodes(id) ON DELETE SET NULL,
  edge_id uuid REFERENCES supply_chain.edges(id) ON DELETE SET NULL,

  -- Fee-specific details
  procurement_tier_level integer,
  financing_term_days integer,
  marketplace_category text,
  tariff_code text,
  logistics_route text,

  -- Status and timing
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'confirmed', 'paid', 'cancelled')),
  transaction_date date NOT NULL DEFAULT CURRENT_DATE,
  revenue_recognition_date date,
  payment_date date,

  -- Metadata
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  metadata jsonb DEFAULT '{}'::jsonb
);

CREATE INDEX idx_revenue_tracking_tenant ON supply_chain.revenue_tracking_by_type(tenant_id);
CREATE INDEX idx_revenue_tracking_network ON supply_chain.revenue_tracking_by_type(network_id);
CREATE INDEX idx_revenue_tracking_buyer ON supply_chain.revenue_tracking_by_type(buyer_id);
CREATE INDEX idx_revenue_tracking_type ON supply_chain.revenue_tracking_by_type(revenue_type);
CREATE INDEX idx_revenue_tracking_status ON supply_chain.revenue_tracking_by_type(status);
CREATE INDEX idx_revenue_tracking_date ON supply_chain.revenue_tracking_by_type(transaction_date);

CREATE OR REPLACE FUNCTION supply_chain.update_revenue_tracking_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER revenue_tracking_update_timestamp
BEFORE UPDATE ON supply_chain.revenue_tracking_by_type
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_revenue_tracking_timestamp();

-- Enable RLS
ALTER TABLE supply_chain.revenue_tracking_by_type ENABLE ROW LEVEL SECURITY;

CREATE POLICY revenue_tracking_by_type_tenant_isolation
  ON supply_chain.revenue_tracking_by_type
  USING (tenant_id = auth.uid()::uuid)
  WITH CHECK (tenant_id = auth.uid()::uuid);
