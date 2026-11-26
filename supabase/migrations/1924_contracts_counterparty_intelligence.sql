-- CONTRACTS: REAL-TIME COUNTERPARTY INTELLIGENCE ENGINE
-- Live performance tracking + risk prediction

-- ============================================================================
-- PERFORMANCE TRACKING: Payment, Delivery, Quality History
-- ============================================================================

CREATE TABLE contracts.counterparty_payment_history (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  counterparty_id uuid NOT NULL,

  -- Transaction
  invoice_date DATE,
  due_date DATE,
  paid_date DATE,

  invoice_amount DECIMAL(18,2),
  paid_amount DECIMAL(18,2),
  currency TEXT DEFAULT 'USD',

  -- Performance
  days_late INTEGER GENERATED ALWAYS AS (
    CASE
      WHEN paid_date > due_date THEN (paid_date - due_date)::INTEGER
      ELSE 0
    END
  ) STORED,

  -- Status
  payment_status TEXT CHECK (payment_status IN ('on_time', 'late', 'disputed', 'partial', 'unpaid')),

  created_at TIMESTAMP DEFAULT NOW()
);

CREATE INDEX idx_payment_history_counterparty ON contracts.counterparty_payment_history(counterparty_id);
CREATE INDEX idx_payment_history_days_late ON contracts.counterparty_payment_history(days_late);

-- Delivery performance
CREATE TABLE contracts.counterparty_delivery_history (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  counterparty_id uuid NOT NULL,
  contract_id uuid REFERENCES contracts.contracts(id),

  -- Delivery
  promised_delivery_date DATE,
  actual_delivery_date DATE,

  quantity_ordered DECIMAL(18,4),
  quantity_delivered DECIMAL(18,4),

  -- Performance
  days_early_or_late INTEGER GENERATED ALWAYS AS (
    (promised_delivery_date - actual_delivery_date)::INTEGER
  ) STORED,

  fulfillment_pct DECIMAL(5,2) GENERATED ALWAYS AS (
    ROUND((quantity_delivered / NULLIF(quantity_ordered, 0)) * 100, 2)
  ) STORED,

  -- Quality
  defect_count INTEGER,
  defect_rate DECIMAL(5,2),

  -- Status
  delivery_status TEXT CHECK (delivery_status IN ('on_time', 'late', 'early', 'partial', 'cancelled')),

  created_at TIMESTAMP DEFAULT NOW()
);

CREATE INDEX idx_delivery_history_counterparty ON contracts.counterparty_delivery_history(counterparty_id);

-- Quality tracking
CREATE TABLE contracts.counterparty_quality_issues (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  counterparty_id uuid NOT NULL,

  issue_date DATE,
  issue_type TEXT CHECK (issue_type IN ('defect', 'contamination', 'missing_items', 'damage', 'documentation_error')) NOT NULL,

  severity TEXT CHECK (severity IN ('minor', 'moderate', 'major', 'critical')),

  -- Impact
  units_affected INTEGER,
  cost_to_remedy DECIMAL(18,2),
  resolution_time_days INTEGER,

  status TEXT CHECK (status IN ('open', 'resolved', 'escalated')) DEFAULT 'open',

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- REAL-TIME PERFORMANCE SCORING
-- ============================================================================

CREATE TABLE contracts.counterparty_performance_scores (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  counterparty_id uuid NOT NULL REFERENCES contracts.counterparty_profiles(id),

  score_date DATE DEFAULT CURRENT_DATE,

  -- Component scores
  payment_score DECIMAL(3,2), -- 0-100: Based on payment history
  delivery_score DECIMAL(3,2), -- 0-100: On-time, complete delivery
  quality_score DECIMAL(3,2), -- 0-100: Defect-free products
  communication_score DECIMAL(3,2), -- 0-100: Responsiveness, transparency

  -- Overall
  composite_score DECIMAL(3,2) GENERATED ALWAYS AS (
    ROUND((payment_score * 0.4 + delivery_score * 0.3 + quality_score * 0.2 + communication_score * 0.1), 2)
  ) STORED,

  -- Trend
  score_vs_last_month DECIMAL(5,2), -- Change from previous month
  score_vs_last_year DECIMAL(5,2),

  -- Status
  performance_tier TEXT CHECK (performance_tier IN ('exceptional', 'good', 'acceptable', 'poor', 'at_risk')), -- Derived from composite_score

  created_at TIMESTAMP DEFAULT NOW()
);

CREATE INDEX idx_scores_counterparty ON contracts.counterparty_performance_scores(counterparty_id);
CREATE INDEX idx_scores_composite ON contracts.counterparty_performance_scores(composite_score DESC);

-- ============================================================================
-- BREACH & RISK INDICATORS
-- ============================================================================

CREATE TABLE contracts.counterparty_risk_signals (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  counterparty_id uuid NOT NULL,

  -- Signal type
  signal_type TEXT CHECK (signal_type IN ('payment_delay', 'quality_decline', 'communication_gap', 'financial_stress', 'market_signal', 'legal_issue', 'third_party_feedback')) NOT NULL,

  signal_date DATE,
  signal_description TEXT,

  -- Severity
  risk_level TEXT CHECK (risk_level IN ('low', 'medium', 'high', 'critical')) DEFAULT 'medium',

  -- Source
  signal_source TEXT, -- 'payment_system', 'delivery_tracking', 'customer_feedback', 'news', 'financial_data'

  -- Response
  action_taken TEXT,
  resolved BOOLEAN DEFAULT false,
  resolved_on DATE,

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- BREACH PREDICTION (Before it happens)
-- ============================================================================

CREATE TABLE contracts.counterparty_breach_forecast (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  contract_id uuid NOT NULL REFERENCES contracts.contracts(id),
  counterparty_id uuid NOT NULL,

  forecast_date DATE DEFAULT CURRENT_DATE,
  forecast_horizon_days INTEGER, -- Predict for next X days

  -- Predictions
  payment_breach_probability DECIMAL(3,2), -- 0-100%
  delivery_breach_probability DECIMAL(3,2),
  quality_breach_probability DECIMAL(3,2),
  contract_termination_probability DECIMAL(3,2),

  -- Confidence
  prediction_confidence DECIMAL(3,2),

  -- Contributing factors
  top_risk_factors TEXT[], -- Top 3-5 risks

  -- Recommendations
  recommended_actions TEXT[],

  -- Actual outcome
  actual_breach BOOLEAN,
  actual_breach_type TEXT,
  actual_breach_date DATE,

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- NEGOTIATION LEVERAGE SCORING
-- ============================================================================

CREATE TABLE contracts.negotiation_leverage_analysis (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  contract_id uuid NOT NULL REFERENCES contracts.contracts(id),
  counterparty_id uuid NOT NULL,

  analysis_date DATE DEFAULT CURRENT_DATE,

  -- Our leverage
  our_contract_importance_to_them DECIMAL(3,2), -- 0-100: How much do they need us?
  our_switch_cost TEXT CHECK (our_switch_cost IN ('very_high', 'high', 'moderate', 'low')), -- Cost for them to replace us

  -- Their leverage
  their_market_position TEXT CHECK (their_market_position IN ('monopoly', 'oligopoly', 'competitive', 'fragmented')),
  their_payment_reputation TEXT CHECK (their_payment_reputation IN ('excellent', 'good', 'acceptable', 'poor')),

  -- Negotiation position
  our_overall_leverage TEXT CHECK (our_overall_leverage IN ('very_strong', 'strong', 'balanced', 'weak', 'very_weak')),
  recommended_concessions TEXT[], -- What we can give up
  must_haves TEXT[], -- Non-negotiable

  -- Opportunity
  renegotiation_opportunity TEXT, -- 'immediate', 'next_renewal', 'not_recommended'
  estimated_value_improvement DECIMAL(5,2), -- % improvement possible
  estimated_improvement_amount DECIMAL(18,2),

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- MARKET INTELLIGENCE & EXTERNAL SIGNALS
-- ============================================================================

CREATE TABLE contracts.counterparty_market_signals (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  counterparty_id uuid NOT NULL,

  signal_date DATE,
  signal_category TEXT CHECK (signal_category IN ('leadership_change', 'financial_announcement', 'acquisition', 'bankruptcy', 'lawsuit', 'market_expansion', 'capacity_change')) NOT NULL,

  signal_title TEXT,
  signal_source TEXT,
  signal_severity TEXT CHECK (signal_severity IN ('positive', 'neutral', 'negative')) DEFAULT 'neutral',

  -- Impact
  likely_impact_on_performance TEXT,
  recommended_action TEXT,

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- RELATIONSHIP HISTORY
-- ============================================================================

CREATE TABLE contracts.counterparty_relationship_history (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  counterparty_id uuid NOT NULL REFERENCES contracts.counterparty_profiles(id),

  -- Relationship span
  relationship_start_date DATE,
  relationship_end_date DATE,

  -- Volume
  total_contracts_count INTEGER,
  total_contract_value DECIMAL(18,2),

  -- Performance cumulative
  avg_payment_days_late DECIMAL(5,2),
  disputes_count INTEGER,
  breaches_count INTEGER,

  -- Satisfaction
  satisfaction_rating DECIMAL(3,2), -- 0-10
  would_recommend_to_others BOOLEAN,

  -- Status
  active BOOLEAN DEFAULT true,

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- COMPETITIVE INTELLIGENCE
-- ============================================================================

CREATE TABLE contracts.competitive_intelligence (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  counterparty_id uuid NOT NULL,

  -- Intelligence
  competitor_name TEXT,
  competing_on_term TEXT, -- 'price', 'payment_terms', 'delivery_speed', 'quality'

  their_offering TEXT,
  our_advantage TEXT,
  our_disadvantage TEXT,

  -- Business impact
  loss_risk TEXT CHECK (loss_risk IN ('low', 'medium', 'high')),
  mitigation_strategy TEXT,

  created_at TIMESTAMP DEFAULT NOW()
);

GRANT SELECT, INSERT, UPDATE ON contracts.counterparty_payment_history TO authenticated;
GRANT SELECT, INSERT, UPDATE ON contracts.counterparty_performance_scores TO authenticated;
