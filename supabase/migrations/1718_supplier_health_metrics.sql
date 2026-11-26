-- Phase 4: Supplier Health Metrics
-- Time-series health scores tracking supplier stability

CREATE TABLE supply_chain.supplier_health_metrics (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  network_id uuid NOT NULL REFERENCES supply_chain.networks(id) ON DELETE CASCADE,
  node_id uuid NOT NULL REFERENCES supply_chain.nodes(id) ON DELETE CASCADE,
  metric_date date NOT NULL,

  -- Core health indicators (0-100 scale)
  financial_health_score numeric DEFAULT 50 CHECK (financial_health_score >= 0 AND financial_health_score <= 100),
  operational_health_score numeric DEFAULT 50 CHECK (operational_health_score >= 0 AND operational_health_score <= 100),
  regulatory_compliance_score numeric DEFAULT 50 CHECK (regulatory_compliance_score >= 0 AND regulatory_compliance_score <= 100),
  environmental_score numeric DEFAULT 50 CHECK (environmental_score >= 0 AND environmental_score <= 100),

  -- Component indicators
  debt_to_equity_ratio numeric,
  current_ratio numeric,
  revenue_growth_percent numeric,
  profit_margin_percent numeric,
  on_time_delivery_percent numeric,
  defect_rate_percent numeric,

  -- Risk factors (0-100 scale, higher = more risky)
  bankruptcy_risk_score numeric DEFAULT 0 CHECK (bankruptcy_risk_score >= 0 AND bankruptcy_risk_score <= 100),
  regulatory_risk_score numeric DEFAULT 0 CHECK (regulatory_risk_score >= 0 AND regulatory_risk_score <= 100),
  environmental_risk_score numeric DEFAULT 0 CHECK (environmental_risk_score >= 0 AND environmental_risk_score <= 100),

  -- Overall composite score
  overall_health_score numeric DEFAULT 50 CHECK (overall_health_score >= 0 AND overall_health_score <= 100),
  health_trend text DEFAULT 'stable' CHECK (health_trend IN ('improving', 'stable', 'declining', 'unknown')),

  -- Trend analysis
  score_change_7d numeric,
  score_change_30d numeric,

  source_data jsonb DEFAULT '{}'::jsonb, -- raw metrics data
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  UNIQUE(network_id, node_id, metric_date)
);

CREATE INDEX idx_health_metrics_network ON supply_chain.supplier_health_metrics(network_id);
CREATE INDEX idx_health_metrics_node ON supply_chain.supplier_health_metrics(node_id);
CREATE INDEX idx_health_metrics_date ON supply_chain.supplier_health_metrics(metric_date DESC);
CREATE INDEX idx_health_metrics_overall_score ON supply_chain.supplier_health_metrics(overall_health_score);
CREATE INDEX idx_health_metrics_bankruptcy_risk ON supply_chain.supplier_health_metrics(bankruptcy_risk_score);
CREATE INDEX idx_health_metrics_tenant ON supply_chain.supplier_health_metrics(tenant_id);

CREATE OR REPLACE FUNCTION supply_chain.update_health_metrics_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER health_metrics_update_timestamp
BEFORE UPDATE ON supply_chain.supplier_health_metrics
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_health_metrics_timestamp();

-- Grant access
GRANT SELECT, INSERT, UPDATE ON supply_chain.supplier_health_metrics TO authenticated;
