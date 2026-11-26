-- CONTRACTS: AUTONOMOUS NEGOTIATION ENGINE
-- AI-powered counter-proposals, playbooks, term recommendations

-- ============================================================================
-- NEGOTIATION SESSION TRACKING
-- ============================================================================

CREATE TABLE contracts.negotiation_sessions (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  contract_id uuid NOT NULL REFERENCES contracts.contracts(id),

  -- Session
  session_type TEXT CHECK (session_type IN ('renewal', 'renegotiation', 'amendment', 'new_deal')) NOT NULL,
  session_start_date DATE,
  expected_completion_date DATE,

  -- Parties
  our_lead TEXT,
  their_lead TEXT,

  -- Status
  session_status TEXT CHECK (session_status IN ('proposed', 'accepted', 'active', 'paused', 'concluded')) DEFAULT 'proposed',

  -- Tracking
  rounds_completed INTEGER DEFAULT 0,

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- PROPOSAL GENERATION & TRACKING
-- ============================================================================

CREATE TABLE contracts.counter_proposals (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  negotiation_session_id uuid NOT NULL REFERENCES contracts.negotiation_sessions(id),

  -- Proposal
  proposal_round INTEGER,
  proposal_date DATE,

  -- Source
  proposal_direction TEXT CHECK (proposal_direction IN ('ours', 'theirs')) NOT NULL,

  -- Terms
  proposed_payment_terms TEXT,
  proposed_delivery_schedule TEXT,
  proposed_pricing DECIMAL(18,2),
  proposed_volume_min DECIMAL(18,2),
  proposed_contract_duration_months INTEGER,
  proposed_key_terms JSONB,

  -- Advanced terms
  proposed_penalties_clauses JSONB,
  proposed_liability_cap DECIMAL(18,2),
  proposed_termination_notice_days INTEGER,

  -- Our AI analysis
  ai_analysis JSONB, -- {feasibility: 'high', roi_impact: 2.5, risk_level: 'low'}
  recommended_response TEXT,

  -- Response
  response_date DATE,
  response_text TEXT,
  response_proposed_counter JSONB,

  -- Status
  proposal_status TEXT CHECK (proposal_status IN ('pending_review', 'under_consideration', 'accepted', 'rejected', 'countered', 'expired')) DEFAULT 'pending_review',

  created_at TIMESTAMP DEFAULT NOW()
);

CREATE INDEX idx_proposals_session ON contracts.counter_proposals(negotiation_session_id);
CREATE INDEX idx_proposals_status ON contracts.counter_proposals(proposal_status);

-- ============================================================================
-- PLAYBOOK MANAGEMENT
-- ============================================================================

CREATE TABLE contracts.negotiation_playbooks_v2 (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),

  -- Classification
  industry_code TEXT,
  contract_type TEXT,
  deal_size_range TEXT,

  -- Strategy
  our_position TEXT CHECK (our_position IN ('strong', 'balanced', 'weak')) DEFAULT 'balanced',
  their_position TEXT CHECK (their_position IN ('strong', 'balanced', 'weak')),

  -- Playbook steps
  opening_strategy TEXT,
  key_negotiation_points TEXT[], -- What to prioritize

  -- Concessions strategy
  must_haves TEXT[], -- Non-negotiable
  nice_to_haves TEXT[], -- We want but can compromise
  concessions_sequence TEXT[], -- Order to concede
  concession_values JSONB, -- {term_1: dollar_value, term_2: ...}

  -- Counterparty strategy
  predicted_their_tactics TEXT[],
  counter_tactics TEXT[],

  -- Outcomes
  target_outcome JSONB, -- Ideal terms
  acceptable_outcome JSONB, -- Minimum acceptable
  walk_away_point JSONB, -- Don't go below this

  -- Timing
  recommended_start_timing TEXT,
  pressure_points TEXT[],

  created_at TIMESTAMP DEFAULT NOW()
);

-- Pre-populate top playbooks
INSERT INTO contracts.negotiation_playbooks_v2
(industry_code, contract_type, deal_size_range, our_position, must_haves, concessions_sequence)
VALUES
('IND_SFT', 'SaaS License', '$1M-$5M', 'balanced', ARRAY['data security', 'uptime SLA', 'termination clause'], ARRAY['discount percentage', 'payment terms', 'contract duration']),
('IND_MFG', 'Supply', '$2M-$10M', 'balanced', ARRAY['quality standards', 'delivery schedule', 'force majeure'], ARRAY['volume discount', 'payment terms', 'warranty period']),
('IND_RET', 'Distribution', '$500K-$2M', 'strong', ARRAY['exclusivity', 'display requirements', 'markdown allowance'], ARRAY['payment terms', 'return policy', 'ordering minimums']);

-- ============================================================================
-- SETTLEMENT ZONE CALCULATION
-- ============================================================================

CREATE TABLE contracts.settlement_zone_analysis (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  negotiation_session_id uuid NOT NULL REFERENCES contracts.negotiation_sessions(id),

  analysis_date DATE DEFAULT CURRENT_DATE,

  -- Our position
  our_reservation_price DECIMAL(18,2), -- Min we'll accept
  our_asking_price DECIMAL(18,2), -- Max we ask for

  -- Their position
  their_reservation_price DECIMAL(18,2), -- Min they'll accept
  their_asking_price DECIMAL(18,2), -- Max they ask for

  -- Zone
  settlement_zone_exists BOOLEAN GENERATED ALWAYS AS (
    our_reservation_price >= their_asking_price OR their_reservation_price >= our_asking_price
  ) STORED,

  settlement_zone_min DECIMAL(18,2) GENERATED ALWAYS AS (
    GREATEST(our_asking_price, their_asking_price)
  ) STORED,

  settlement_zone_max DECIMAL(18,2) GENERATED ALWAYS AS (
    LEAST(our_reservation_price, their_reservation_price)
  ) STORED,

  settlement_zone_width DECIMAL(18,2) GENERATED ALWAYS AS (
    GREATEST(0, settlement_zone_max - settlement_zone_min)
  ) STORED,

  -- Recommendation
  recommended_offer DECIMAL(18,2),
  recommendation_rationale TEXT,

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- SUCCESS PROBABILITY SCORING
-- ============================================================================

CREATE TABLE contracts.negotiation_success_scoring (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  negotiation_session_id uuid NOT NULL REFERENCES contracts.negotiation_sessions(id),

  score_date DATE DEFAULT CURRENT_DATE,

  -- Factors (0-100 each)
  our_leverage_score DECIMAL(3,2),
  relationship_strength_score DECIMAL(3,2),
  market_conditions_score DECIMAL(3,2), -- Favorable to us?
  counterparty_financial_health_score DECIMAL(3,2),
  timing_score DECIMAL(3,2),

  -- Composite
  overall_success_probability DECIMAL(3,2) GENERATED ALWAYS AS (
    ROUND((our_leverage_score * 0.3 + relationship_strength_score * 0.2 + market_conditions_score * 0.2 + counterparty_financial_health_score * 0.15 + timing_score * 0.15), 2)
  ) STORED,

  -- Recommendation
  recommendation TEXT CHECK (recommendation IN ('prioritize', 'proceed', 'reconsider', 'escalate')) DEFAULT 'proceed',
  key_success_factors TEXT[],
  key_risks TEXT[],

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- AI TERM RECOMMENDATION ENGINE
-- ============================================================================

CREATE TABLE contracts.ai_term_recommendations (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  negotiation_session_id uuid NOT NULL REFERENCES contracts.negotiation_sessions(id),

  recommendation_date DATE DEFAULT CURRENT_DATE,

  -- Term
  term_category TEXT NOT NULL, -- 'payment', 'delivery', 'liability', 'warranty', 'termination'
  term_name TEXT,

  -- Recommendation
  recommended_value JSONB,
  recommendation_confidence DECIMAL(3,2), -- 0-100%

  -- Rationale
  based_on_benchmarks BOOLEAN, -- Is this from market data?
  based_on_historical BOOLEAN, -- Based on our past deals?

  -- Alternatives
  alternative_options JSONB, -- [{value, pros, cons}, ...]

  -- ROI
  financial_impact DECIMAL(18,2),
  risk_impact TEXT,

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- NEGOTIATION HISTORY & LEARNING
-- ============================================================================

CREATE TABLE contracts.negotiation_outcome_analysis (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),

  -- Deal
  contract_id uuid NOT NULL REFERENCES contracts.contracts(id),
  negotiation_session_id uuid NOT NULL REFERENCES contracts.negotiation_sessions(id),

  analysis_date DATE DEFAULT CURRENT_DATE,

  -- What we aimed for vs got
  target_terms JSONB,
  actual_terms JSONB,
  win_rate_pct DECIMAL(5,2), -- % of targets achieved

  -- Performance
  negotiation_efficiency TEXT CHECK (negotiation_efficiency IN ('excellent', 'good', 'acceptable', 'poor')),
  negotiation_duration_days INTEGER,
  rounds_required INTEGER,

  -- Satisfaction
  our_satisfaction DECIMAL(3,2), -- 0-10
  their_satisfaction_estimated DECIMAL(3,2),
  relationship_impact TEXT CHECK (relationship_impact IN ('strengthened', 'maintained', 'weakened')),

  -- Learning
  what_worked_well TEXT[],
  what_to_improve TEXT[],
  key_learnings TEXT[],

  created_at TIMESTAMP DEFAULT NOW()
);

GRANT SELECT, INSERT, UPDATE ON contracts.negotiation_sessions TO authenticated;
GRANT SELECT, INSERT ON contracts.counter_proposals TO authenticated;
