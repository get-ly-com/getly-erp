-- CONTRACTS: PREDICTIVE ML MODELS TABLE
-- Breach prediction, execution forecasting, success scoring

-- ============================================================================
-- UNIFIED ML FEATURES & TRAINING DATA
-- ============================================================================

CREATE TABLE contracts.ml_training_data (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),

  -- Contract reference
  contract_id uuid NOT NULL REFERENCES contracts.contracts(id),
  counterparty_id uuid NOT NULL,

  -- Feature window
  feature_date DATE,
  prediction_target_date DATE, -- What date are we predicting for?

  -- CONTRACT FEATURES
  -- Basics
  contract_value DECIMAL(18,2),
  contract_duration_months INTEGER,
  contract_age_months INTEGER,

  -- Terms complexity
  num_obligations INTEGER,
  num_payment_terms INTEGER,
  num_delivery_terms INTEGER,
  num_compliance_terms INTEGER,
  term_complexity_score DECIMAL(3,2),
  has_penalties BOOLEAN,
  has_volume_discounts BOOLEAN,
  has_force_majeure BOOLEAN,

  -- COUNTERPARTY FEATURES
  -- Payment behavior
  avg_payment_days_late DECIMAL(5,2),
  payment_on_time_pct DECIMAL(5,2),
  payment_volatility DECIMAL(5,2), -- Std dev of payment days
  payment_last_12m_on_time_pct DECIMAL(5,2),
  payment_trend DECIMAL(5,2), -- Getting better or worse?

  -- Delivery behavior
  avg_delivery_days_late DECIMAL(5,2),
  delivery_on_time_pct DECIMAL(5,2),
  delivery_complete_pct DECIMAL(5,2),
  delivery_trend DECIMAL(5,2),

  -- Quality
  defect_rate_pct DECIMAL(5,2),
  quality_trend DECIMAL(5,2),

  -- Financial health
  financial_health_score DECIMAL(3,2),
  credit_rating_numeric INTEGER, -- 1-10 scale
  liquidity_indicator TEXT CHECK (liquidity_indicator IN ('strong', 'adequate', 'tight', 'strained')),
  bankruptcy_risk_pct DECIMAL(5,2),

  -- MARKET FEATURES
  -- Industry/market
  industry_code TEXT,
  market_volatility_index DECIMAL(5,2),
  supply_chain_stress_index DECIMAL(5,2),
  currency_volatility DECIMAL(5,2),

  -- Competitive
  num_competitors_in_market INTEGER,
  our_market_share_pct DECIMAL(5,2),
  switching_cost_level TEXT CHECK (switching_cost_level IN ('very_high', 'high', 'moderate', 'low')),

  -- HISTORICAL PERFORMANCE
  -- Similar contracts
  similar_contracts_breach_rate DECIMAL(5,2),
  similar_contracts_dispute_rate DECIMAL(5,2),

  -- Relationship
  total_contracts_with_party INTEGER,
  relationship_duration_months INTEGER,
  historical_disputes_count INTEGER,
  historical_breaches_count INTEGER,

  -- TARGET VARIABLES (for training)
  target_breach_occurred BOOLEAN,
  target_dispute_occurred BOOLEAN,
  target_contract_terminated BOOLEAN,
  target_revenue_captured_pct DECIMAL(5,2),
  target_days_to_resolution INTEGER,

  created_at TIMESTAMP DEFAULT NOW()
);

CREATE INDEX idx_ml_training_contract ON contracts.ml_training_data(contract_id);
CREATE INDEX idx_ml_training_target ON contracts.ml_training_data(target_breach_occurred);

-- ============================================================================
-- MODEL VERSIONS & PERFORMANCE
-- ============================================================================

CREATE TABLE contracts.ml_model_registry (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),

  model_name TEXT NOT NULL,
  model_type TEXT CHECK (model_type IN ('breach_prediction', 'revenue_opportunity', 'negotiation_success', 'execution_forecast')) NOT NULL,

  model_version TEXT,
  training_date DATE,

  -- Deployment
  is_active BOOLEAN DEFAULT false,
  deployed_date TIMESTAMP,

  -- Performance metrics
  training_accuracy DECIMAL(3,2),
  validation_accuracy DECIMAL(3,2),
  test_accuracy DECIMAL(3,2),

  precision DECIMAL(3,2),
  recall DECIMAL(3,2),
  f1_score DECIMAL(3,2),
  auc_roc DECIMAL(3,2),

  -- Data
  training_samples_count INTEGER,
  feature_count INTEGER,

  -- Hyperparameters
  model_config JSONB,

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- REAL-TIME PREDICTIONS
-- ============================================================================

CREATE TABLE contracts.ml_predictions_real_time (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  contract_id uuid NOT NULL REFERENCES contracts.contracts(id),

  prediction_date DATE DEFAULT CURRENT_DATE,
  prediction_time TIMESTAMP DEFAULT NOW(),

  -- Model info
  model_id uuid NOT NULL REFERENCES contracts.ml_model_registry(id),
  model_version TEXT,

  -- Prediction: Breach probability
  breach_probability DECIMAL(3,2), -- 0-100%
  breach_confidence DECIMAL(3,2),
  predicted_breach_type TEXT,
  predicted_breach_days_until INTEGER,

  -- Prediction: Revenue opportunity
  unclaimed_revenue_predicted DECIMAL(18,2),
  revenue_capture_probability DECIMAL(3,2),

  -- Prediction: Negotiation success
  renegotiation_success_probability DECIMAL(3,2),
  recommended_concessions TEXT[],

  -- Prediction: Execution
  execution_forecast JSONB, -- {revenue_impact: 150000, risk_level: 'low', ...}

  -- Top contributing factors
  top_factors TEXT[], -- Most influential features

  -- Actual outcome (after prediction window)
  actual_outcome JSONB,
  actual_outcome_recorded_at TIMESTAMP,
  prediction_accuracy_score DECIMAL(3,2), -- How accurate was this?

  created_at TIMESTAMP DEFAULT NOW()
);

CREATE INDEX idx_predictions_contract ON contracts.ml_predictions_real_time(contract_id);
CREATE INDEX idx_predictions_breach_prob ON contracts.ml_predictions_real_time(breach_probability DESC);

-- ============================================================================
-- RECOMMENDATION ENGINE
-- ============================================================================

CREATE TABLE contracts.ml_recommendations (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  contract_id uuid NOT NULL REFERENCES contracts.contracts(id),

  recommendation_date DATE DEFAULT CURRENT_DATE,

  -- What's being recommended
  recommendation_type TEXT CHECK (recommendation_type IN ('renegotiate', 'escalate', 'intensify_monitoring', 'claim_revenue', 'terminate', 'early_renewal', 'rate_increase', 'diversify')) NOT NULL,
  recommendation_priority TEXT CHECK (recommendation_priority IN ('critical', 'high', 'medium', 'low')) DEFAULT 'medium',

  -- Justification
  recommendation_reason TEXT,
  supporting_data JSONB,

  -- Action items
  recommended_action TEXT,
  recommended_timing TEXT,
  responsible_party TEXT,

  -- Potential outcomes
  expected_value_impact DECIMAL(18,2),
  success_probability DECIMAL(3,2),

  -- Status
  recommendation_status TEXT CHECK (recommendation_status IN ('pending', 'accepted', 'in_progress', 'completed', 'rejected')) DEFAULT 'pending',
  actioned_on DATE,

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

CREATE INDEX idx_recommendations_contract ON contracts.ml_recommendations(contract_id);
CREATE INDEX idx_recommendations_priority ON contracts.ml_recommendations(recommendation_priority);

-- ============================================================================
-- ANOMALY DETECTION
-- ============================================================================

CREATE TABLE contracts.contract_anomalies_detected (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  contract_id uuid NOT NULL REFERENCES contracts.contracts(id),

  anomaly_date DATE,
  anomaly_type TEXT CHECK (anomaly_type IN ('payment_pattern_change', 'delivery_deterioration', 'quality_spike', 'communication_gap', 'financial_distress', 'market_shock')) NOT NULL,

  anomaly_score DECIMAL(3,2), -- 0-100: How anomalous?

  description TEXT,
  historical_baseline JSONB, -- What was normal?
  current_observation JSONB, -- What we're seeing now

  -- Severity
  severity TEXT CHECK (severity IN ('minor', 'moderate', 'major')),

  -- Action
  recommended_response TEXT,
  escalate_to uuid,

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- MODEL DRIFT MONITORING
-- ============================================================================

CREATE TABLE contracts.ml_model_monitoring (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),

  model_id uuid NOT NULL REFERENCES contracts.ml_model_registry(id),
  monitoring_date DATE DEFAULT CURRENT_DATE,

  -- Performance drift
  current_accuracy DECIMAL(3,2),
  accuracy_vs_deployment DECIMAL(5,2), -- Change since deployment

  -- Data drift
  data_distribution_changed BOOLEAN,
  feature_importance_shift JSONB, -- Top factors changing?

  -- Prediction drift
  prediction_volume_change DECIMAL(5,2), -- % change in predictions vs baseline

  -- Health status
  model_health_status TEXT CHECK (model_health_status IN ('healthy', 'warning', 'critical')) DEFAULT 'healthy',

  -- Actions
  recommended_actions TEXT[],
  retraining_recommended BOOLEAN,

  created_at TIMESTAMP DEFAULT NOW()
);

GRANT SELECT ON contracts.ml_training_data TO authenticated;
GRANT SELECT ON contracts.ml_predictions_real_time TO authenticated;
GRANT SELECT ON contracts.ml_recommendations TO authenticated;
