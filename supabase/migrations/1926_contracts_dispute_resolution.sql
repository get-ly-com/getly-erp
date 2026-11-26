-- CONTRACTS: DISPUTE PREVENTION & AUTONOMOUS RESOLUTION

-- ============================================================================
-- DISPUTE TRACKING & EVIDENCE MANAGEMENT
-- ============================================================================

CREATE TABLE contracts.contract_disputes (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  contract_id uuid NOT NULL REFERENCES contracts.contracts(id),

  -- Dispute definition
  dispute_date DATE,
  dispute_type TEXT CHECK (dispute_type IN ('payment', 'delivery', 'quality', 'scope', 'compliance', 'liability')) NOT NULL,
  description TEXT NOT NULL,

  -- Parties
  initiated_by TEXT CHECK (initiated_by IN ('us', 'counterparty', 'third_party')) NOT NULL,
  claimed_amount DECIMAL(18,2),

  -- Status
  status TEXT CHECK (status IN ('reported', 'acknowledged', 'investigating', 'in_negotiation', 'escalated', 'resolved', 'arbitration', 'litigation')) DEFAULT 'reported',

  -- Timeline
  reported_on TIMESTAMP DEFAULT NOW(),
  acknowledged_on TIMESTAMP,
  resolved_on TIMESTAMP,

  -- Resolution
  resolution_method TEXT CHECK (resolution_method IN ('negotiation', 'mediation', 'arbitration', 'litigation', 'written_off')) DEFAULT 'negotiation',
  settled_amount DECIMAL(18,2),
  settlement_date DATE,

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

CREATE INDEX idx_disputes_contract ON contracts.contract_disputes(contract_id);
CREATE INDEX idx_disputes_status ON contracts.contract_disputes(status);

-- Evidence & documentation
CREATE TABLE contracts.dispute_evidence (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  dispute_id uuid NOT NULL REFERENCES contracts.contract_disputes(id),

  -- Evidence
  evidence_type TEXT CHECK (evidence_type IN ('email', 'invoice', 'delivery_proof', 'quality_report', 'communication_log', 'contract_term', 'payment_record')) NOT NULL,
  evidence_title TEXT,
  evidence_description TEXT,

  -- File
  file_reference TEXT, -- S3 path or document ID
  file_name TEXT,
  file_size_bytes INTEGER,

  -- Metadata
  created_date DATE,
  relevance_score DECIMAL(3,2), -- 0-100: How relevant is this evidence?

  submitted_by uuid,
  submitted_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- ESCALATION PATH & RESOLUTION
-- ============================================================================

CREATE TABLE contracts.dispute_escalation_path (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  dispute_id uuid NOT NULL REFERENCES contracts.contract_disputes(id),

  -- Escalation sequence
  escalation_level INTEGER, -- 1, 2, 3...
  escalated_from TEXT, -- Previous owner
  escalated_to TEXT, -- New owner/department

  escalation_reason TEXT,
  escalation_date TIMESTAMP,

  -- Context at escalation
  unresolved_issues TEXT[],
  recommended_next_steps TEXT[],

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- SETTLEMENT NEGOTIATION LOG
-- ============================================================================

CREATE TABLE contracts.settlement_negotiations (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  dispute_id uuid NOT NULL REFERENCES contracts.contract_disputes(id),

  -- Negotiation round
  negotiation_round INTEGER,
  round_start_date DATE,
  round_end_date DATE,

  -- Positions
  our_initial_position DECIMAL(18,2),
  our_final_offer DECIMAL(18,2),
  their_initial_position DECIMAL(18,2),
  their_final_offer DECIMAL(18,2),

  -- Settlement
  agreed_amount DECIMAL(18,2),
  agreed_payment_terms TEXT,

  -- Outcome
  negotiation_outcome TEXT CHECK (negotiation_outcome IN ('agreement', 'partial_agreement', 'impasse', 'escalation')) DEFAULT 'impasse',

  notes TEXT,

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- LITIGATION TRACKING (If needed)
-- ============================================================================

CREATE TABLE contracts.litigation_cases (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  dispute_id uuid NOT NULL REFERENCES contracts.contract_disputes(id),

  -- Case
  case_number TEXT,
  court TEXT,
  case_start_date DATE,
  expected_resolution_date DATE,

  -- Parties
  our_counsel TEXT,
  opposing_counsel TEXT,
  judge_assigned TEXT,

  -- Status
  case_status TEXT CHECK (case_status IN ('filed', 'discovery', 'motion', 'trial_scheduled', 'trial_ongoing', 'concluded')) DEFAULT 'filed',

  -- Estimates
  estimated_cost DECIMAL(18,2),
  estimated_outcome_range JSONB, -- {best_case: 100000, worst_case: -50000}

  -- Evidence
  key_documents TEXT[], -- File refs

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- BREACH PREVENTION (Before disputes happen)
-- ============================================================================

CREATE TABLE contracts.breach_prevention_actions (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  contract_id uuid NOT NULL REFERENCES contracts.contracts(id),

  -- Trigger
  prevention_trigger TEXT CHECK (prevention_trigger IN ('payment_at_risk', 'delivery_delayed', 'quality_concern', 'communication_gap')) NOT NULL,
  risk_signal_date DATE,

  -- Action
  action_type TEXT CHECK (action_type IN ('reminder', 'escalation', 'early_intervention', 'renegotiation')) NOT NULL,
  action_description TEXT,

  -- Execution
  action_initiated_on TIMESTAMP DEFAULT NOW(),
  initiated_by uuid,

  -- Outcome
  action_status TEXT CHECK (action_status IN ('pending', 'in_progress', 'successful', 'unsuccessful')) DEFAULT 'pending',
  outcome TEXT,
  success_indicator BOOLEAN,

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- DISPUTE PATTERN ANALYSIS
-- ============================================================================

CREATE TABLE contracts.dispute_pattern_analysis (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id uuid NOT NULL,
  company_id uuid NOT NULL,

  analysis_date DATE DEFAULT CURRENT_DATE,

  -- Patterns
  total_disputes_ytd INTEGER,
  avg_dispute_value DECIMAL(18,2),

  -- By type
  disputes_by_type JSONB, -- {payment: 5, delivery: 3, quality: 2}

  -- By counterparty
  most_litigious_parties TEXT[], -- Top parties by dispute count

  -- Trends
  dispute_rate_vs_prior_year DECIMAL(5,2),
  resolution_time_avg_days DECIMAL(5,2),
  settlement_rate_pct DECIMAL(5,2), -- % of disputes that settle

  -- Root causes
  root_cause_analysis TEXT[], -- Most common causes

  -- Recommendations
  prevention_recommendations TEXT[],

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- PREVENTION PLAYBOOK
-- ============================================================================

CREATE TABLE contracts.dispute_prevention_playbook (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),

  -- Trigger & prevention
  dispute_type TEXT NOT NULL,
  early_warning_signs TEXT[],

  -- Steps
  prevention_steps TEXT[],
  escalation_sequence JSONB,

  -- Resources
  required_expertise TEXT[],
  required_documentation TEXT[],

  -- Success metrics
  success_indicators TEXT[],

  created_at TIMESTAMP DEFAULT NOW()
);

-- Pre-populate playbooks
INSERT INTO contracts.dispute_prevention_playbook
(dispute_type, early_warning_signs, prevention_steps)
VALUES
('payment', ARRAY['payment delayed 5+ days', 'partial payment', 'payment inquiry emails'], ARRAY['send friendly reminder', 'review payment status', 'contact AP team', 'escalate if 10+ days late']),
('delivery', ARRAY['delivery tracking shows delay', 'no shipment confirmation', 'communication gap'], ARRAY['check status with fulfillment', 'contact carrier', 'prepare for adjustment', 'escalate if >3 days']),
('quality', ARRAY['customer complaint', 'defect report', 'return request'], ARRAY['investigate root cause', 'document issues', 'prepare corrective action', 'involve quality team']);

GRANT SELECT, INSERT, UPDATE ON contracts.contract_disputes TO authenticated;
GRANT SELECT, INSERT ON contracts.dispute_evidence TO authenticated;
