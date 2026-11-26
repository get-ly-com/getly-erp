-- CONTRACTS: PORTFOLIO OPTIMIZATION & STRATEGY FEEDBACK
-- CFO dashboards, board reports, risk aggregation

-- ============================================================================
-- PORTFOLIO ANALYSIS
-- ============================================================================

CREATE TABLE contracts.portfolio_analysis (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id uuid NOT NULL,
  company_id uuid NOT NULL,

  analysis_date DATE DEFAULT CURRENT_DATE,
  analysis_period TEXT DEFAULT 'annual', -- 'quarterly', 'annual'

  -- Volume
  total_contracts INTEGER,
  active_contracts INTEGER,
  expiring_contracts_next_90_days INTEGER,

  -- Value
  total_portfolio_value DECIMAL(18,2),
  avg_contract_value DECIMAL(18,2),
  median_contract_value DECIMAL(18,2),

  -- Concentration
  top_10_pct_contract_pct DECIMAL(5,2), -- % of portfolio value in top 10 contracts
  top_vendor_concentration DECIMAL(5,2), -- % of spend with single largest vendor

  -- Risk
  high_risk_contract_count INTEGER,
  high_risk_contract_value DECIMAL(18,2),

  -- Performance
  avg_payment_days_late DECIMAL(5,2),
  contract_breach_rate DECIMAL(5,2), -- %

  -- Revenue
  unclaimed_revenue_total DECIMAL(18,2),

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- TERM CLUSTERING & OPTIMIZATION
-- ============================================================================

CREATE TABLE contracts.term_standardization_analysis (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id uuid NOT NULL,
  company_id uuid NOT NULL,

  analysis_date DATE DEFAULT CURRENT_DATE,

  -- Current state
  payment_term_range TEXT, -- e.g., "15-90 days"
  payment_term_distribution JSONB, -- {net_30: 25, net_45: 40, net_60: 35}

  -- Opportunity
  standardized_term_recommendation TEXT, -- e.g., "net 30"
  contracts_not_standardized INTEGER,

  -- ROI
  cash_flow_improvement_days DECIMAL(5,2),
  cash_flow_improvement_value DECIMAL(18,2),

  -- Delivery terms
  delivery_term_variance TEXT,
  recommended_standardization TEXT,

  -- Liability
  liability_cap_range TEXT, -- e.g., "$100K-$5M"
  avg_liability_cap DECIMAL(18,2),
  recommendation TEXT,

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- RENEGOTIATION ROADMAP
-- ============================================================================

CREATE TABLE contracts.renegotiation_roadmap (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id uuid NOT NULL,
  company_id uuid NOT NULL,

  roadmap_created_date DATE DEFAULT CURRENT_DATE,
  roadmap_period TEXT, -- e.g., 'next_90_days'
  roadmap_start_date DATE,
  roadmap_end_date DATE,

  -- Prioritized list
  renegotiation_sequence JSONB, -- [{priority: 1, contract_id, reason, estimated_roi, difficulty}, ...]

  -- Totals
  contracts_to_renegotiate INTEGER,
  estimated_total_value_capture DECIMAL(18,2),
  estimated_completion_rate DECIMAL(3,2), -- % expected to complete

  -- Success factors
  key_success_factors TEXT[],
  resource_requirements TEXT,

  -- Status
  roadmap_status TEXT CHECK (roadmap_status IN ('draft', 'approved', 'active', 'completed')) DEFAULT 'draft',

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

-- Track progress on roadmap
CREATE TABLE contracts.renegotiation_progress (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  roadmap_id uuid NOT NULL REFERENCES contracts.renegotiation_roadmap(id),
  contract_id uuid NOT NULL REFERENCES contracts.contracts(id),

  -- Progress
  priority_sequence INTEGER,
  status TEXT CHECK (status IN ('pending', 'in_progress', 'completed', 'skipped')) DEFAULT 'pending',

  started_on DATE,
  completed_on DATE,

  -- Outcome
  negotiation_result TEXT, -- 'successful', 'partial', 'unsuccessful', 'postponed'
  value_captured DECIMAL(18,2),
  actual_roi_pct DECIMAL(5,2),

  lessons_learned TEXT,

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- CFO DASHBOARD DATA
-- ============================================================================

CREATE TABLE contracts.cfo_dashboard_data (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id uuid NOT NULL,
  company_id uuid NOT NULL,

  dashboard_date DATE DEFAULT CURRENT_DATE,

  -- Cash flow impact
  contracts_impact_working_capital DECIMAL(18,2),
  avg_payment_terms_days DECIMAL(5,2),
  cash_conversion_cycle_impact_days DECIMAL(5,2),

  -- Working capital
  total_ar_exposure DECIMAL(18,2), -- Accounts receivable tied to contracts
  total_ap_exposure DECIMAL(18,2), -- Accounts payable tied to contracts
  ar_days_outstanding DECIMAL(5,2),
  ap_days_outstanding DECIMAL(5,2),

  -- Financial risk
  total_liability_exposure DECIMAL(18,2), -- Max liability from all contracts
  critical_risk_exposure DECIMAL(18,2),

  -- Margin impact
  portfolio_margin_impact_pct DECIMAL(5,2),
  revenue_quality_score DECIMAL(3,2), -- How predictable is revenue?

  -- Opportunity
  value_at_risk DECIMAL(18,2), -- Contracts that could breach soon
  value_up_for_improvement DECIMAL(18,2), -- Renegotiation opportunities

  -- Forecast
  revenue_forecast_next_quarter DECIMAL(18,2),
  margin_forecast_next_quarter DECIMAL(5,2),

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- BOARD REPORT DATA
-- ============================================================================

CREATE TABLE contracts.board_report_data (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id uuid NOT NULL,
  company_id uuid NOT NULL,

  report_date DATE DEFAULT CURRENT_DATE,
  report_period TEXT, -- 'Q3 2026', 'FY 2026'

  -- Strategic overview
  strategic_themes TEXT[], -- Key themes to report

  -- Performance
  portfolio_health_summary TEXT,
  key_metrics JSONB, -- {active_contracts: 150, total_value: $50M, avg_breach_rate: 2%}

  -- Risk & opportunity
  top_risks TEXT[], -- Top 3 risks and mitigations
  top_opportunities TEXT[], -- Top 3 opportunities and ROI

  -- Trends
  portfolio_value_trend_pct DECIMAL(5,2), -- YoY change
  risk_trend TEXT CHECK (risk_trend IN ('improving', 'stable', 'deteriorating')),
  revenue_capture_trend DECIMAL(5,2),

  -- Recommendations to board
  executive_recommendations TEXT[],

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- CONTRACT DEPENDENCY ANALYSIS
-- ============================================================================

CREATE TABLE contracts.contract_dependency_map (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  source_contract_id uuid NOT NULL REFERENCES contracts.contracts(id),

  -- Dependency
  dependent_on_contract_id uuid NOT NULL REFERENCES contracts.contracts(id),
  dependency_type TEXT CHECK (dependency_type IN ('supply_chain', 'revenue_sharing', 'mutual_obligation', 'sequential')) NOT NULL,

  -- Impact
  if_source_breaches JSONB, -- What happens to dependent contract?
  mitigation_strategy TEXT,

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- MARKET BENCHMARKING
-- ============================================================================

CREATE TABLE contracts.market_benchmarks (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),

  -- Classification
  industry_code TEXT,
  contract_type TEXT,
  deal_size_range TEXT, -- e.g., "$1M-$5M"

  -- Benchmarks (industry average)
  avg_payment_days DECIMAL(5,2),
  avg_delivery_days DECIMAL(5,2),
  avg_contract_duration_months DECIMAL(5,2),

  avg_breach_rate_pct DECIMAL(5,2),
  avg_dispute_rate_pct DECIMAL(5,2),

  typical_volume_discount_pct DECIMAL(5,2),
  typical_early_pay_discount_pct DECIMAL(5,2),

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- COMPETITIVE POSITION ANALYSIS
-- ============================================================================

CREATE TABLE contracts.competitive_position (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  contract_id uuid NOT NULL REFERENCES contracts.contracts(id),

  analysis_date DATE DEFAULT CURRENT_DATE,

  -- Comparison to market
  our_payment_terms_vs_market TEXT, -- 'better', 'same', 'worse'
  our_delivery_capability_vs_market TEXT,
  our_pricing_vs_market TEXT,

  -- Competitive threats
  competitors JSONB, -- [{name, our_advantage, their_advantage}, ...]
  win_probability DECIMAL(3,2), -- 0-100: If renegotiating, likelihood of keeping contract
  loss_risk_pct DECIMAL(3,2),

  created_at TIMESTAMP DEFAULT NOW()
);

GRANT SELECT ON contracts.portfolio_analysis TO authenticated;
GRANT SELECT ON contracts.cfo_dashboard_data TO authenticated;
GRANT SELECT ON contracts.board_report_data TO authenticated;
