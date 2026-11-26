-- CONTRACTS: STRATEGY FEEDBACK TO EXECUTIVE TEAM

-- ============================================================================
-- CFO DASHBOARD: Working Capital & Cash Flow Impact
-- ============================================================================

CREATE TABLE contracts.cfo_working_capital_impact (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id uuid NOT NULL,
  company_id uuid NOT NULL,

  dashboard_date DATE DEFAULT CURRENT_DATE,

  -- AR impact
  ar_days_outstanding DECIMAL(5,2),
  ar_tied_to_contracts DECIMAL(18,2),
  ar_impact_vs_target_days DECIMAL(5,2),

  -- AP impact
  ap_days_outstanding DECIMAL(5,2),
  ap_tied_to_contracts DECIMAL(18,2),
  ap_impact_vs_optimal DECIMAL(5,2),

  -- Cash conversion cycle
  cash_conversion_cycle_days DECIMAL(5,2),
  ccc_improvement_opportunity_days DECIMAL(5,2),
  ccc_cash_value DECIMAL(18,2),

  -- Forecast
  wc_forecast_next_quarter DECIMAL(18,2),
  ccc_forecast_next_quarter DECIMAL(5,2),

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- TREASURY DASHBOARD: Currency & Rate Risk
-- ============================================================================

CREATE TABLE contracts.treasury_fx_exposure (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id uuid NOT NULL,
  company_id uuid NOT NULL,

  exposure_date DATE DEFAULT CURRENT_DATE,

  -- By currency
  fx_exposures JSONB, -- {EUR: {exposure: 2000000, net_position: 500000, risk_level: 'high'}, ...}

  -- Hedging
  unhedged_exposure_total DECIMAL(18,2),
  hedged_exposure_total DECIMAL(18,2),

  -- Risk scenarios
  fx_impact_if_usd_weak_pct DECIMAL(5,2), -- Impact if USD weakens 5%
  fx_impact_if_usd_strong_pct DECIMAL(5,2),

  -- Recommendations
  hedge_recommendations TEXT[],

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- REVENUE QUALITY METRICS
-- ============================================================================

CREATE TABLE contracts.revenue_quality_dashboard (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id uuid NOT NULL,
  company_id uuid NOT NULL,

  dashboard_date DATE DEFAULT CURRENT_DATE,

  -- Revenue characteristics
  revenue_from_long_term_contracts DECIMAL(5,2), -- %
  revenue_from_subscription_model DECIMAL(5,2),
  revenue_from_one_time_deals DECIMAL(5,2),

  -- Predictability
  revenue_volatility_coefficient DECIMAL(3,2), -- How predictable?
  revenue_concentration_top_10 DECIMAL(5,2), -- % of revenue

  -- Risk
  revenue_at_risk_from_breach_probability DECIMAL(18,2),
  revenue_dependent_on_key_customers DECIMAL(5,2), -- %

  -- Quality score
  revenue_quality_score DECIMAL(3,2), -- 0-100

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- BOARD-LEVEL RISK DASHBOARD
-- ============================================================================

CREATE TABLE contracts.board_risk_dashboard (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id uuid NOT NULL,
  company_id uuid NOT NULL,

  dashboard_date DATE DEFAULT CURRENT_DATE,
  dashboard_quarter TEXT,

  -- Strategic risks
  key_risks JSONB, -- [{risk: 'supply_concentration', severity: 'high', value_at_risk: 50000000, mitigation: '...'}, ...]

  -- Financial risks
  total_liability_exposure DECIMAL(18,2),
  litigation_risk_exposure DECIMAL(18,2),
  contract_breach_probability DECIMAL(3,2), -- Weighted across portfolio

  -- Opportunities
  key_opportunities JSONB, -- [{opportunity: 'renegotiation', potential_value: 2000000, difficulty: 'medium'}, ...]
  total_value_opportunity DECIMAL(18,2),

  -- Compliance
  contracts_non_compliant JSONB, -- {policy_1: 15, policy_2: 8}
  regulatory_exposure TEXT[],

  -- Governance
  board_recommendations TEXT[],

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- OPERATIONS DASHBOARD: Obligation Performance
-- ============================================================================

CREATE TABLE contracts.operations_obligation_dashboard (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id uuid NOT NULL,
  company_id uuid NOT NULL,

  dashboard_date DATE DEFAULT CURRENT_DATE,

  -- Performance
  total_obligations INTEGER,
  obligations_on_time_pct DECIMAL(5,2),
  obligations_overdue INTEGER,
  obligations_at_risk INTEGER,

  -- By type
  delivery_on_time_pct DECIMAL(5,2),
  payment_on_time_pct DECIMAL(5,2),
  compliance_audit_completion_pct DECIMAL(5,2),

  -- Escalations
  escalations_active INTEGER,
  escalations_unresolved_avg_days DECIMAL(5,2),

  -- Forecast
  expected_delays_next_30_days INTEGER,

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- RELATIONSHIP SCORECARD
-- ============================================================================

CREATE TABLE contracts.counterparty_relationship_scorecard (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),

  counterparty_id uuid NOT NULL REFERENCES contracts.counterparty_profiles(id),

  scorecard_date DATE DEFAULT CURRENT_DATE,

  -- Performance scores
  delivery_performance DECIMAL(3,2),
  quality_performance DECIMAL(3,2),
  payment_performance DECIMAL(3,2),
  communication_performance DECIMAL(3,2),
  innovation_performance DECIMAL(3,2),

  -- Overall
  overall_relationship_health DECIMAL(3,2) GENERATED ALWAYS AS (
    ROUND((delivery_performance + quality_performance + payment_performance + communication_performance + innovation_performance) / 5, 2)
  ) STORED,

  -- Trend
  vs_prior_quarter DECIMAL(5,2),
  vs_prior_year DECIMAL(5,2),

  -- Strategic classification
  strategic_importance TEXT CHECK (strategic_importance IN ('critical', 'high', 'medium', 'low')),
  recommended_tier TEXT CHECK (recommended_tier IN ('preferred', 'standard', 'monitored', 'probation')),

  -- Notes
  key_strengths TEXT[],
  areas_for_improvement TEXT[],

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- EXECUTIVE SUMMARY REPORTS
-- ============================================================================

CREATE TABLE contracts.executive_summary_reports (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id uuid NOT NULL,
  company_id uuid NOT NULL,

  report_date DATE DEFAULT CURRENT_DATE,
  report_type TEXT CHECK (report_type IN ('monthly', 'quarterly', 'annual')) DEFAULT 'monthly',

  -- Key metrics
  executive_summary JSONB, -- {contracts_active: 150, total_value: '$50M', health_score: 78}

  -- Top stories
  top_strategic_news TEXT[], -- Key wins/risks to highlight

  -- By audience
  cfo_summary TEXT, -- Working capital, revenue quality
  coo_summary TEXT, -- Obligation performance, delivery
  ceo_summary TEXT, -- Strategic risks, opportunities, competitive position

  -- Data supporting
  supporting_data JSONB,

  created_at TIMESTAMP DEFAULT NOW()
);

GRANT SELECT ON contracts.cfo_working_capital_impact TO authenticated;
GRANT SELECT ON contracts.board_risk_dashboard TO authenticated;
GRANT SELECT ON contracts.executive_summary_reports TO authenticated;
