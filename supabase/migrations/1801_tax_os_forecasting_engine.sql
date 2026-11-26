-- TAX OS - 24-MONTH FORECASTING ENGINE & SCENARIO MODELING
-- Pillar 5: Predictive tax liability, cash flow integration, sensitivity analysis

CREATE TABLE tax_os.tax_forecast_scenarios (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Scenario metadata
  scenario_name TEXT NOT NULL,
  scenario_type TEXT NOT NULL, -- "baseline", "growth", "contraction", "expansion", "restructure", "custom"

  -- Time horizon
  forecast_start_date DATE NOT NULL,
  forecast_end_date DATE NOT NULL, -- Up to 24 months

  -- Assumptions
  assumptions JSONB, -- {
                      --   "revenue_growth_percent": 15,
                      --   "employee_growth": 5,
                      --   "new_locations": ["AE-DXB", "SA-RYD"],
                      --   "new_products": ["digital_services"],
                      --   "cost_increase_percent": 8
                      -- }

  -- Calculated projections
  projected_revenue NUMERIC(15,2),
  projected_net_income NUMERIC(15,2),
  projected_expenses NUMERIC(15,2),

  -- Tax projections (by pillar)
  projected_federal_tax NUMERIC(15,2),
  projected_state_tax NUMERIC(15,2),
  projected_vat NUMERIC(15,2),
  projected_payroll_tax NUMERIC(15,2),
  projected_dividend_tax NUMERIC(15,2),
  projected_transfer_pricing_exposure NUMERIC(15,2),

  -- Total & effective rate
  projected_total_tax NUMERIC(15,2),
  projected_effective_tax_rate NUMERIC(5,2),

  -- Cash flow impact
  estimated_cash_outflow_tax NUMERIC(15,2),
  estimated_cash_outflow_penalties NUMERIC(15,2),
  total_cash_impact NUMERIC(15,2),

  -- Optimization opportunities identified
  identified_savings NUMERIC(15,2),
  savings_confidence NUMERIC(3,2), -- 0.00-1.00

  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

-- Monthly tax liability projection (granular forecast)
CREATE TABLE tax_os.tax_liability_monthly (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  scenario_id UUID NOT NULL REFERENCES tax_os.tax_forecast_scenarios(id),

  forecast_month DATE NOT NULL, -- First day of month

  -- Revenue & income
  projected_revenue NUMERIC(15,2),
  projected_net_income NUMERIC(15,2),

  -- Tax by type
  estimated_federal_tax NUMERIC(15,2),
  estimated_state_tax NUMERIC(15,2),
  estimated_vat NUMERIC(15,2),
  estimated_payroll_tax NUMERIC(15,2),

  -- Totals
  total_estimated_tax NUMERIC(15,2),
  cash_outflow_due_date DATE,

  -- Warnings & opportunities
  flags JSONB, -- {
            --   "cash_flow_warning": "Tax due on 15th, cash low on 16th",
            --   "optimization_opportunity": "Timing this expense next month saves $5K"
            -- }

  created_at TIMESTAMP DEFAULT now()
);

-- Sensitivity analysis (what if analysis)
CREATE TABLE tax_os.sensitivity_analysis (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  scenario_id UUID NOT NULL REFERENCES tax_os.tax_forecast_scenarios(id),

  variable_name TEXT NOT NULL, -- "revenue_growth", "employee_count", "cogs_ratio"
  base_value NUMERIC(15,2),

  -- Sensitivity parameters
  low_value NUMERIC(15,2),
  mid_value NUMERIC(15,2),
  high_value NUMERIC(15,2),

  -- Impact
  tax_impact_low NUMERIC(15,2),
  tax_impact_mid NUMERIC(15,2),
  tax_impact_high NUMERIC(15,2),

  -- Elasticity
  tax_elasticity NUMERIC(5,3), -- How sensitive tax is to this variable

  created_at TIMESTAMP DEFAULT now()
);

-- Early warning triggers (predictive alerts)
CREATE TABLE tax_os.tax_alert_triggers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  alert_type TEXT NOT NULL, -- "threshold_breach", "regulation_change", "audit_risk_increase", "cash_flow_impact"
  severity TEXT NOT NULL, -- "info", "warning", "critical"

  -- What triggered it
  trigger_condition TEXT,
  trigger_data JSONB,

  -- When
  triggered_at TIMESTAMP DEFAULT now(),
  forecast_impact_date DATE,

  -- Action
  recommended_action TEXT,
  estimated_savings NUMERIC(15,2),

  acknowledged BOOLEAN DEFAULT false,
  acknowledged_at TIMESTAMP,

  created_at TIMESTAMP DEFAULT now()
);

-- ============================================================================
-- INDEXES
-- ============================================================================

CREATE INDEX idx_tax_forecast_scenarios_tenant_company ON tax_os.tax_forecast_scenarios(tenant_id, company_id);
CREATE INDEX idx_tax_liability_monthly_scenario ON tax_os.tax_liability_monthly(scenario_id, forecast_month);
CREATE INDEX idx_sensitivity_analysis_scenario ON tax_os.sensitivity_analysis(scenario_id);
CREATE INDEX idx_tax_alerts_company ON tax_os.tax_alert_triggers(tenant_id, company_id);

-- Enable RLS
ALTER TABLE tax_os.tax_forecast_scenarios ENABLE ROW LEVEL SECURITY;
ALTER TABLE tax_os.tax_liability_monthly ENABLE ROW LEVEL SECURITY;
ALTER TABLE tax_os.sensitivity_analysis ENABLE ROW LEVEL SECURITY;
ALTER TABLE tax_os.tax_alert_triggers ENABLE ROW LEVEL SECURITY;

CREATE POLICY forecast_scenarios_isolation ON tax_os.tax_forecast_scenarios
  FOR ALL USING (tenant_id = auth.uid());

COMMENT ON TABLE tax_os.tax_forecast_scenarios IS 'Pillar 5: 24-month tax forecasting with scenario modeling and sensitivity analysis';
