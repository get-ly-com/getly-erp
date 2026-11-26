-- Phase 4: Supply Chain Risk Signals
-- Tracks identified risks with severity, type, and affected nodes

CREATE TABLE supply_chain.risk_signals (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  network_id uuid NOT NULL REFERENCES supply_chain.networks(id) ON DELETE CASCADE,
  node_id uuid REFERENCES supply_chain.nodes(id) ON DELETE SET NULL,
  risk_type text NOT NULL CHECK (risk_type IN (
    'supplier_bankruptcy',
    'price_spike',
    'tariff_change',
    'port_congestion',
    'currency_volatility',
    'geopolitical_risk',
    'quality_degradation',
    'capacity_constraint'
  )),
  severity text NOT NULL DEFAULT 'medium' CHECK (severity IN ('low', 'medium', 'high', 'critical')),
  detected_at timestamptz NOT NULL DEFAULT now(),
  impact_start_date date,
  impact_end_date date,
  estimated_impact_value numeric, -- in base currency
  probability_percent integer DEFAULT 50 CHECK (probability_percent >= 0 AND probability_percent <= 100),
  confidence_score numeric DEFAULT 0.5 CHECK (confidence_score >= 0 AND confidence_score <= 1),
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'mitigated', 'resolved', 'false_alarm')),
  mitigation_plan text,
  source_data jsonb DEFAULT '{}'::jsonb, -- stores original signal data
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE
);

CREATE INDEX idx_risk_signals_network ON supply_chain.risk_signals(network_id);
CREATE INDEX idx_risk_signals_node ON supply_chain.risk_signals(node_id);
CREATE INDEX idx_risk_signals_type ON supply_chain.risk_signals(risk_type);
CREATE INDEX idx_risk_signals_severity ON supply_chain.risk_signals(severity);
CREATE INDEX idx_risk_signals_status ON supply_chain.risk_signals(status);
CREATE INDEX idx_risk_signals_detected ON supply_chain.risk_signals(detected_at DESC);
CREATE INDEX idx_risk_signals_tenant ON supply_chain.risk_signals(tenant_id);

CREATE OR REPLACE FUNCTION supply_chain.update_risk_signals_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER risk_signals_update_timestamp
BEFORE UPDATE ON supply_chain.risk_signals
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_risk_signals_timestamp();

-- Grant access
GRANT SELECT, INSERT, UPDATE ON supply_chain.risk_signals TO authenticated;
