-- TAX OS - DASHBOARD ANALYTICS & KPI LAYER
-- Pillar 9: Tax as strategic KPI

CREATE TABLE tax_os.tax_kpi_dashboard (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Snapshot date
  snapshot_date DATE DEFAULT CURRENT_DATE,

  -- Core metrics
  effective_tax_rate NUMERIC(5,2),
  effective_tax_rate_target NUMERIC(5,2),
  effective_tax_rate_vs_target NUMERIC(5,2),

  -- By region/jurisdiction
  tax_rate_by_jurisdiction JSONB, -- {"US": 21.0, "AE": 0.0, "UK": 19.0}

  -- By entity
  tax_rate_by_entity JSONB,

  -- Tax efficiency
  tax_efficiency_score NUMERIC(3,2), -- 0.00-1.00
  tax_efficiency_vs_peers NUMERIC(5,2), -- Percentile

  -- Savings pipeline
  identified_annual_savings NUMERIC(15,2),
  in_flight_savings NUMERIC(15,2),
  executed_savings_ytd NUMERIC(15,2),

  -- Compliance status
  compliance_risk_score NUMERIC(3,2),
  audit_exposure_days NUMERIC(5,1), -- How many days until high-risk items expire/change

  -- Cash impact
  estimated_tax_cash_outflow_annual NUMERIC(15,2),
  estimated_penalties_exposure NUMERIC(15,2),

  created_at TIMESTAMP DEFAULT now()
);

-- Tax efficiency trends
CREATE TABLE tax_os.tax_efficiency_trends (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  trend_date DATE,

  -- Metrics
  effective_tax_rate NUMERIC(5,2),
  tax_to_revenue_percent NUMERIC(5,2),

  -- Efficiency
  optimization_score NUMERIC(3,2),
  compliance_score NUMERIC(3,2),

  created_at TIMESTAMP DEFAULT now()
);

-- Peer comparison
CREATE TABLE tax_os.peer_tax_comparison (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  comparison_date DATE,
  industry_code TEXT,
  jurisdiction TEXT,
  company_size_range TEXT,

  -- Your metrics
  your_effective_tax_rate NUMERIC(5,2),
  your_tax_efficiency NUMERIC(3,2),
  your_audit_risk NUMERIC(3,2),

  -- Peer metrics
  peer_median_tax_rate NUMERIC(5,2),
  peer_median_efficiency NUMERIC(3,2),
  peer_median_audit_risk NUMERIC(3,2),

  -- Top performers
  top_10_tax_rate NUMERIC(5,2),
  top_10_efficiency NUMERIC(3,2),

  -- Your position
  your_percentile INTEGER, -- 0-100
  position_vs_median NUMERIC(5,2), -- Positive = better

  created_at TIMESTAMP DEFAULT now()
);

-- ROI tracking for executed strategies
CREATE TABLE tax_os.strategy_roi_tracking (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  strategy_id UUID REFERENCES tax_os.strategy_recommendations(id),

  -- Forecast vs actual
  predicted_annual_savings NUMERIC(15,2),
  actual_annual_savings NUMERIC(15,2),
  prediction_accuracy NUMERIC(5,2),

  -- By period
  savings_by_month JSONB, -- {"2024-01": 15000, "2024-02": 18000}

  -- Cumulative
  cumulative_savings NUMERIC(15,2),
  months_to_roi INTEGER,
  roi_percent NUMERIC(5,2),

  created_at TIMESTAMP DEFAULT now()
);

-- Audit exposure tracking
CREATE TABLE tax_os.audit_exposure_tracker (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  tracking_date DATE,

  -- Exposure metrics
  total_audit_exposure NUMERIC(15,2), -- Potential adjustment amount
  high_risk_exposure NUMERIC(15,2),
  medium_risk_exposure NUMERIC(15,2),
  low_risk_exposure NUMERIC(15,2),

  -- By area
  exposure_by_area JSONB, -- {"transfer_pricing": 500000, "deductions": 150000}

  -- Probabilities
  audit_probability_percent NUMERIC(5,2),
  adjustment_probability_percent NUMERIC(5,2),

  -- Trend
  exposure_trend TEXT, -- "increasing", "stable", "decreasing"

  created_at TIMESTAMP DEFAULT now()
);

-- ============================================================================
-- MATERIALIZED VIEWS FOR PERFORMANCE
-- ============================================================================

CREATE MATERIALIZED VIEW tax_os.company_tax_summary AS
SELECT
  c.tenant_id,
  c.company_id,
  CURRENT_DATE as snapshot_date,
  COALESCE(k.effective_tax_rate, 0) as effective_tax_rate,
  COALESCE(k.identified_annual_savings, 0) as identified_savings,
  COALESCE(k.executed_savings_ytd, 0) as executed_savings,
  COALESCE(k.compliance_risk_score, 0.5) as compliance_risk,
  COALESCE(k.audit_exposure_days, 180) as days_until_high_risk_expires
FROM tax_os.company_tax_profiles c
LEFT JOIN tax_os.tax_kpi_dashboard k ON c.company_id = k.company_id AND c.tenant_id = k.tenant_id;

CREATE INDEX idx_company_tax_summary ON tax_os.company_tax_summary(tenant_id, company_id);

-- ============================================================================
-- INDEXES
-- ============================================================================

CREATE INDEX idx_tax_kpi_dashboard_company ON tax_os.tax_kpi_dashboard(tenant_id, company_id, snapshot_date);
CREATE INDEX idx_tax_efficiency_trends_company ON tax_os.tax_efficiency_trends(tenant_id, company_id);
CREATE INDEX idx_peer_comparison_industry ON tax_os.peer_tax_comparison(industry_code, jurisdiction);
CREATE INDEX idx_strategy_roi_tracking_company ON tax_os.strategy_roi_tracking(tenant_id, company_id);
CREATE INDEX idx_audit_exposure_tracker_company ON tax_os.audit_exposure_tracker(tenant_id, company_id);

-- Enable RLS
ALTER TABLE tax_os.tax_kpi_dashboard ENABLE ROW LEVEL SECURITY;
ALTER TABLE tax_os.tax_efficiency_trends ENABLE ROW LEVEL SECURITY;
ALTER TABLE tax_os.peer_tax_comparison ENABLE ROW LEVEL SECURITY;
ALTER TABLE tax_os.strategy_roi_tracking ENABLE ROW LEVEL SECURITY;
ALTER TABLE tax_os.audit_exposure_tracker ENABLE ROW LEVEL SECURITY;

COMMENT ON TABLE tax_os.tax_kpi_dashboard IS 'Pillar 9: Real-time tax KPIs and dashboards';
