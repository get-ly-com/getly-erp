-- CONTRACTS: ML EXTRACTION & OCR ENGINE
-- Extract terms, obligations, risks from any contract document

CREATE TABLE contracts.extraction_config (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),

  -- ML Model metadata
  model_name TEXT NOT NULL,
  model_version TEXT,

  -- Term patterns to extract
  term_patterns JSONB, -- {payment_terms: ["net \\d+", "due (\\d+) days"], ...}

  -- Industry-specific configs
  industry_code TEXT,
  industry_adjustments JSONB,

  -- Accuracy metrics
  avg_extraction_confidence DECIMAL(3,2),
  avg_extraction_time_ms INTEGER,

  created_at TIMESTAMP DEFAULT NOW()
);

-- Document processing state
CREATE TABLE contracts.contract_documents (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  contract_id uuid REFERENCES contracts.contracts(id),

  document_type TEXT CHECK (document_type IN ('original', 'amendment', 'amendment_draft', 'reference')) DEFAULT 'original',
  file_name TEXT NOT NULL,
  file_size_bytes INTEGER,
  s3_path TEXT,

  -- Processing
  extraction_status TEXT CHECK (extraction_status IN ('pending', 'processing', 'success', 'failed')) DEFAULT 'pending',
  extraction_started_at TIMESTAMP,
  extraction_completed_at TIMESTAMP,

  -- Raw extraction
  extracted_text TEXT, -- Full OCR text
  extracted_pages INTEGER,

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

CREATE INDEX idx_documents_contract ON contracts.contract_documents(contract_id);
CREATE INDEX idx_documents_status ON contracts.contract_documents(extraction_status);

-- ============================================================================
-- EXTRACTION RESULTS: Parsed terms, obligations, risks
-- ============================================================================

CREATE TABLE contracts.extraction_results (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  document_id uuid NOT NULL REFERENCES contracts.contract_documents(id),

  -- Classification
  extraction_type TEXT NOT NULL, -- 'payment_term', 'delivery_obligation', 'risk_flag', 'financial_impact'
  confidence_score DECIMAL(3,2), -- 0-1 confidence

  -- Extracted data
  raw_text TEXT, -- Original text from document
  extracted_value JSONB, -- Structured value

  -- Metadata
  page_number INTEGER,
  section_title TEXT,

  -- Human review
  verified BOOLEAN DEFAULT false,
  verified_by uuid,
  verified_at TIMESTAMP,

  created_at TIMESTAMP DEFAULT NOW()
);

CREATE INDEX idx_extraction_document ON contracts.extraction_results(document_id);
CREATE INDEX idx_extraction_type ON contracts.extraction_results(extraction_type);

-- ============================================================================
-- ML FEATURES: Data for training breach prediction, negotiation scoring
-- ============================================================================

CREATE TABLE contracts.ml_features (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  contract_id uuid NOT NULL REFERENCES contracts.contracts(id),

  -- Contract characteristics
  contract_value DECIMAL(18,2),
  contract_duration_days INTEGER,
  term_complexity_score DECIMAL(3,2), -- 0-100 (how complex are terms?)

  -- Party characteristics
  counterparty_payment_history JSONB, -- {late_pct: 23, avg_days_late: 4.2}
  counterparty_delivery_history JSONB, -- {on_time_pct: 87, avg_days_late: 1.5}
  counterparty_financial_health TEXT,

  -- Market signals
  market_volatility_score DECIMAL(3,2),
  supply_chain_risk TEXT,
  currency_exposure_pct DECIMAL(5,2),

  -- Historical contract performance
  similar_contract_breach_rate DECIMAL(3,2), -- % of similar contracts that breached
  similar_contract_avg_disputes DECIMAL(5,2),

  -- Extracted terms
  has_force_majeure BOOLEAN,
  has_penalty_clauses BOOLEAN,
  has_volume_discounts BOOLEAN,
  num_renewal_conditions INTEGER,

  -- Target variables (for ML training)
  actual_breach BOOLEAN DEFAULT false,
  actual_disputes_count INTEGER DEFAULT 0,
  actual_revenue_captured DECIMAL(18,2) DEFAULT 0,

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

CREATE INDEX idx_ml_features_contract ON contracts.ml_features(contract_id);

-- ============================================================================
-- BREACH PREDICTION MODEL
-- ============================================================================

CREATE TABLE contracts.breach_predictions (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  contract_id uuid NOT NULL REFERENCES contracts.contracts(id),

  -- Prediction output
  breach_probability DECIMAL(3,2), -- 0-100
  confidence_level DECIMAL(3,2),
  prediction_horizon_days INTEGER, -- Predict for next X days

  -- Contributing factors
  top_risk_factors TEXT[], -- Top 5 factors contributing to prediction
  mitigation_recommendations TEXT[],

  -- Model info
  model_version TEXT,
  predicted_at TIMESTAMP DEFAULT NOW(),

  -- Actual outcome (after time passes)
  actual_breach BOOLEAN,
  outcome_recorded_at TIMESTAMP
);

CREATE INDEX idx_predictions_contract ON contracts.breach_predictions(contract_id);
CREATE INDEX idx_predictions_probability ON contracts.breach_predictions(breach_probability DESC);

-- ============================================================================
-- REVENUE OPPORTUNITY ML SCORING
-- ============================================================================

CREATE TABLE contracts.revenue_opportunity_scoring (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  revenue_opportunity_id uuid NOT NULL REFERENCES contracts.revenue_opportunities(id),

  -- Scoring
  claimability_score DECIMAL(3,2), -- 0-100: How likely can we successfully claim?
  success_probability DECIMAL(3,2), -- Based on historical similar claims
  collection_probability DECIMAL(3,2), -- Will counterparty actually pay?

  -- Effort estimate
  effort_hours_to_claim DECIMAL(5,2),
  legal_complexity TEXT CHECK (legal_complexity IN ('simple', 'moderate', 'complex')),

  -- ROI calculation
  expected_revenue DECIMAL(18,2),
  expected_effort_cost DECIMAL(10,2),
  net_roi DECIMAL(5,2), -- %

  -- Recommendation
  recommendation TEXT CHECK (recommendation IN ('prioritize', 'pursue', 'monitor', 'skip')),

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- TEMPLATE LIBRARY: Pre-built extraction patterns for 1,350 industries
-- ============================================================================

CREATE TABLE contracts.industry_extraction_templates (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),

  -- Classification
  industry_code TEXT NOT NULL,
  industry_name TEXT NOT NULL,
  contract_subtype TEXT, -- e.g., "Software License", "Manufacturing Supply"

  -- Template patterns
  common_payment_terms TEXT[],
  common_obligations TEXT[],
  common_risk_flags TEXT[],
  common_financial_metrics JSONB,

  -- ML config
  extraction_patterns JSONB,
  term_weights JSONB, -- Weight different term types

  -- Validation rules
  mandatory_terms TEXT[],
  red_flag_terms TEXT[],

  created_at TIMESTAMP DEFAULT NOW()
);

-- Seed industry templates (sample for key industries)
INSERT INTO contracts.industry_extraction_templates
(industry_code, industry_name, contract_subtype, common_payment_terms, mandatory_terms)
VALUES
('IND_SFT', 'Software', 'SaaS License', ARRAY['net 30', 'net 60', 'annual prepay'], ARRAY['data protection', 'uptime SLA', 'termination notice']),
('IND_MFG', 'Manufacturing', 'Supply Agreement', ARRAY['net 45', 'net 60', '2/10 net 30'], ARRAY['quality standards', 'delivery schedule', 'force majeure']),
('IND_RET', 'Retail', 'Distribution', ARRAY['net 30', 'net 45', 'invoice date'], ARRAY['return policy', 'display requirements', 'markdown allowance']),
('IND_CONS', 'Consulting', 'Service Agreement', ARRAY['net 30', 'monthly retainer', 'hourly billing'], ARRAY['confidentiality', 'IP ownership', 'liability cap']),
('IND_LOG', 'Logistics', 'Freight Agreement', ARRAY['net 30', 'net 60', 'prepay'], ARRAY['service level', 'damage responsibility', 'insurance']);
