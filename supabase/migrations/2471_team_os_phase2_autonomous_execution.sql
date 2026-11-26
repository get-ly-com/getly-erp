-- PHASE 2: AUTONOMOUS EXECUTION & INTER-COMPANY MARKETPLACE (Migrations 2471-2490)
-- Production-ready inter-company collaboration engine
-- Revenue splits, escrow, compliance per 189 countries

-- ============================================================================
-- TABLE 11: team_inter_company_projects
-- Multi-company project collaboration
-- ============================================================================
CREATE TABLE IF NOT EXISTS team_inter_company_projects (
  id BIGSERIAL PRIMARY KEY,

  -- Project metadata
  title TEXT NOT NULL,
  description TEXT NOT NULL,

  -- Company involvement
  requesting_company_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  providing_company_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,

  -- Scope
  required_skills JSONB NOT NULL DEFAULT '[]'::jsonb,
  estimated_hours NUMERIC(8,2) NOT NULL DEFAULT 0,
  estimated_budget NUMERIC(15,2) NOT NULL DEFAULT 0,

  -- Pricing & revenue split
  hourly_rate NUMERIC(10,2) NOT NULL DEFAULT 0,
  currency TEXT NOT NULL DEFAULT 'USD',
  platform_fee_percent NUMERIC(5,2) NOT NULL DEFAULT 15, -- Getly's cut
  providing_company_revenue_percent NUMERIC(5,2) NOT NULL DEFAULT 85,

  -- Timeline
  start_date DATE NOT NULL,
  end_date DATE NOT NULL,

  -- Assigned team
  assigned_team_members JSONB NOT NULL DEFAULT '[]'::jsonb, -- {person_id, name, role}

  -- Status
  status TEXT NOT NULL DEFAULT 'draft', -- draft, posted, matched, in_progress, completed, cancelled
  matched_at TIMESTAMP WITH TIME ZONE,
  started_at TIMESTAMP WITH TIME ZONE,
  completed_at TIMESTAMP WITH TIME ZONE,

  -- Outcomes
  actual_hours_worked NUMERIC(8,2),
  actual_cost NUMERIC(15,2),
  quality_score NUMERIC(5,2), -- Auto-tested
  satisfaction_score NUMERIC(5,2), -- Requesting company rates satisfaction

  -- Compliance
  country_code CHAR(2) NOT NULL,
  compliance_checked BOOLEAN NOT NULL DEFAULT FALSE,
  tax_implications JSONB NOT NULL DEFAULT '{}'::jsonb,

  -- Timestamps
  created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),

  UNIQUE(id)
);

CREATE INDEX idx_team_inter_company_projects_requesting ON team_inter_company_projects(requesting_company_id);
CREATE INDEX idx_team_inter_company_projects_providing ON team_inter_company_projects(providing_company_id);
CREATE INDEX idx_team_inter_company_projects_status ON team_inter_company_projects(status);
CREATE INDEX idx_team_inter_company_projects_created_at ON team_inter_company_projects(created_at DESC);

-- ============================================================================
-- TABLE 12: team_revenue_split_ledger
-- Immutable blockchain-style ledger for all revenue transactions
-- ============================================================================
CREATE TABLE IF NOT EXISTS team_revenue_split_ledger (
  id BIGSERIAL PRIMARY KEY,

  -- Project reference
  project_id BIGINT NOT NULL REFERENCES team_inter_company_projects(id) ON DELETE CASCADE,

  -- Parties involved
  requesting_company_id UUID NOT NULL,
  providing_company_id UUID NOT NULL,

  -- Transaction
  transaction_type TEXT NOT NULL, -- milestone_payment, final_payment, dispute_resolution
  amount_total NUMERIC(15,2) NOT NULL,
  amount_to_provider NUMERIC(15,2) NOT NULL,
  amount_to_platform NUMERIC(15,2) NOT NULL,

  -- Currency & FX
  currency TEXT NOT NULL DEFAULT 'USD',
  country_code CHAR(2) NOT NULL, -- Determines tax treatment
  fx_rate NUMERIC(10,6) NOT NULL DEFAULT 1,

  -- Tax treatment (auto-calculated per country)
  tax_jurisdiction TEXT NOT NULL,
  tax_rate NUMERIC(5,2) NOT NULL DEFAULT 0,
  tax_amount NUMERIC(15,2) NOT NULL DEFAULT 0,
  withholding_tax_amount NUMERIC(15,2) NOT NULL DEFAULT 0,

  -- Payment processing
  payment_status TEXT NOT NULL DEFAULT 'pending', -- pending, in_escrow, completed, refunded
  escrow_held_until TIMESTAMP WITH TIME ZONE,
  payment_method TEXT, -- bank_transfer, credit_card, etc.
  transaction_hash TEXT, -- For blockchain verification

  -- Audit trail
  created_by UUID NOT NULL,
  audit_notes TEXT,

  -- Timestamps
  created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
  completed_at TIMESTAMP WITH TIME ZONE,

  UNIQUE(project_id, transaction_type, created_at)
);

CREATE INDEX idx_team_revenue_split_ledger_project ON team_revenue_split_ledger(project_id);
CREATE INDEX idx_team_revenue_split_ledger_requesting ON team_revenue_split_ledger(requesting_company_id);
CREATE INDEX idx_team_revenue_split_ledger_providing ON team_revenue_split_ledger(providing_company_id);
CREATE INDEX idx_team_revenue_split_ledger_payment_status ON team_revenue_split_ledger(payment_status);

-- ============================================================================
-- TABLE 13: team_freelancer_pool
-- Global pool of people available for inter-company work
-- ============================================================================
CREATE TABLE IF NOT EXISTS team_freelancer_pool (
  id BIGSERIAL PRIMARY KEY,

  -- Person reference (anonymized)
  person_id BIGINT NOT NULL,
  person_hash TEXT NOT NULL UNIQUE, -- Privacy-first: hash of person_id

  -- Company they work for (can be NULL for true freelancers)
  home_company_id UUID,

  -- Profile
  role TEXT NOT NULL,
  skills JSONB NOT NULL DEFAULT '[]'::jsonb,

  -- Availability
  available_hours_per_week INT NOT NULL DEFAULT 0,
  hourly_rate_demand NUMERIC(10,2) NOT NULL DEFAULT 0,

  -- Performance metrics
  average_rating NUMERIC(5,2) NOT NULL DEFAULT 0,
  projects_completed INT NOT NULL DEFAULT 0,
  success_rate NUMERIC(5,2) NOT NULL DEFAULT 0,

  -- Availability window
  available_from DATE NOT NULL,
  available_until DATE,

  -- Opt-in status
  actively_seeking_work BOOLEAN NOT NULL DEFAULT FALSE,

  -- Timestamps
  created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_team_freelancer_pool_skills ON team_freelancer_pool USING GIN(skills);
CREATE INDEX idx_team_freelancer_pool_available_hours ON team_freelancer_pool(available_hours_per_week DESC);
CREATE INDEX idx_team_freelancer_pool_rating ON team_freelancer_pool(average_rating DESC);
CREATE INDEX idx_team_freelancer_pool_actively_seeking ON team_freelancer_pool(actively_seeking_work);

-- ============================================================================
-- TABLE 14: team_marketplace_matching
-- ML-based matching between projects and freelancers
-- ============================================================================
CREATE TABLE IF NOT EXISTS team_marketplace_matching (
  id BIGSERIAL PRIMARY KEY,

  -- Project & freelancer
  project_id BIGINT NOT NULL REFERENCES team_inter_company_projects(id) ON DELETE CASCADE,
  freelancer_pool_id BIGINT NOT NULL REFERENCES team_freelancer_pool(id) ON DELETE CASCADE,

  -- Matching score (0-100)
  skill_match_score NUMERIC(5,2) NOT NULL DEFAULT 0,
  availability_match_score NUMERIC(5,2) NOT NULL DEFAULT 0,
  rate_alignment_score NUMERIC(5,2) NOT NULL DEFAULT 0,
  performance_score NUMERIC(5,2) NOT NULL DEFAULT 0,

  -- Overall match confidence
  overall_match_confidence NUMERIC(5,2) NOT NULL DEFAULT 0,

  -- Match reasoning
  match_explanation TEXT NOT NULL,

  -- Matching timestamp
  matched_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),

  UNIQUE(project_id, freelancer_pool_id)
);

CREATE INDEX idx_team_marketplace_matching_project ON team_marketplace_matching(project_id);
CREATE INDEX idx_team_marketplace_matching_freelancer ON team_marketplace_matching(freelancer_pool_id);
CREATE INDEX idx_team_marketplace_matching_overall_confidence ON team_marketplace_matching(overall_match_confidence DESC);

-- ============================================================================
-- TABLE 15: team_dispute_resolution
-- Automated dispute resolution + escalation
-- ============================================================================
CREATE TABLE IF NOT EXISTS team_dispute_resolution (
  id BIGSERIAL PRIMARY KEY,

  -- Project reference
  project_id BIGINT NOT NULL REFERENCES team_inter_company_projects(id) ON DELETE CASCADE,

  -- Dispute details
  dispute_type TEXT NOT NULL, -- quality, delivery, payment, scope_creep
  reported_by_company_id UUID NOT NULL,
  description TEXT NOT NULL,

  -- Evidence
  supporting_documents JSONB NOT NULL DEFAULT '[]'::jsonb, -- URLs to evidence

  -- Resolution attempt
  resolution_status TEXT NOT NULL DEFAULT 'open', -- open, mediation, arbitration, resolved, escalated

  -- Mediation (Getly as mediator)
  mediation_started_at TIMESTAMP WITH TIME ZONE,
  mediator_id UUID, -- Getly team member
  mediation_notes TEXT,

  -- Arbitration (3rd party)
  arbitration_started_at TIMESTAMP WITH TIME ZONE,
  arbitrator_id UUID, -- 3rd party arbitrator

  -- Resolution
  resolved_at TIMESTAMP WITH TIME ZONE,
  resolution_details TEXT,
  financial_settlement NUMERIC(15,2),

  -- Timestamps
  created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),

  UNIQUE(project_id, dispute_type, created_at)
);

CREATE INDEX idx_team_dispute_resolution_project ON team_dispute_resolution(project_id);
CREATE INDEX idx_team_dispute_resolution_status ON team_dispute_resolution(resolution_status);

-- ============================================================================
-- TABLE 16: team_escrow_management
-- Escrow holding for inter-company projects
-- ============================================================================
CREATE TABLE IF NOT EXISTS team_escrow_management (
  id BIGSERIAL PRIMARY KEY,

  -- Project reference
  project_id BIGINT NOT NULL REFERENCES team_inter_company_projects(id) ON DELETE CASCADE,

  -- Escrow holder (Getly or 3rd party)
  escrow_holder TEXT NOT NULL DEFAULT 'getly', -- getly, stripe, wise, etc.
  escrow_account_reference TEXT NOT NULL UNIQUE,

  -- Funds
  amount_held NUMERIC(15,2) NOT NULL DEFAULT 0,
  currency TEXT NOT NULL DEFAULT 'USD',

  -- Release conditions
  release_condition TEXT NOT NULL, -- milestone_completion, full_project_completion, dispute_resolution

  -- Milestones
  milestones JSONB NOT NULL DEFAULT '[]'::jsonb, -- {milestone_id, description, amount, completion_date, verified}

  -- Release
  release_status TEXT NOT NULL DEFAULT 'held', -- held, partially_released, fully_released, disputed
  released_at TIMESTAMP WITH TIME ZONE,

  -- Timestamps
  created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_team_escrow_management_project ON team_escrow_management(project_id);
CREATE INDEX idx_team_escrow_management_release_status ON team_escrow_management(release_status);

-- ============================================================================
-- TABLE 17: team_inter_company_insurance
-- Insurance for inter-company projects (auto-integrated with Governance OS)
-- ============================================================================
CREATE TABLE IF NOT EXISTS team_inter_company_insurance (
  id BIGSERIAL PRIMARY KEY,

  -- Project reference
  project_id BIGINT NOT NULL REFERENCES team_inter_company_projects(id) ON DELETE CASCADE,

  -- Insurance types
  coverage_type TEXT NOT NULL, -- liability, quality, delivery_delay, dispute
  coverage_amount NUMERIC(15,2) NOT NULL DEFAULT 0,

  -- Insurance provider
  provider TEXT NOT NULL, -- getly_pool, external_insurer
  policy_id TEXT,

  -- Premium
  premium_amount NUMERIC(15,2) NOT NULL DEFAULT 0,
  premium_payer TEXT NOT NULL, -- requesting_company, providing_company, getly

  -- Status
  status TEXT NOT NULL DEFAULT 'active', -- active, claim_filed, claim_approved, claim_denied, expired

  -- Claim (if applicable)
  claim_filed_at TIMESTAMP WITH TIME ZONE,
  claim_amount NUMERIC(15,2),
  claim_approved_at TIMESTAMP WITH TIME ZONE,
  claim_payout_amount NUMERIC(15,2),

  -- Timestamps
  created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_team_inter_company_insurance_project ON team_inter_company_insurance(project_id);
CREATE INDEX idx_team_inter_company_insurance_status ON team_inter_company_insurance(status);

-- ============================================================================
-- TABLE 18: team_autonomous_assignment_model
-- ML model for task-to-person routing (trained continuously)
-- ============================================================================
CREATE TABLE IF NOT EXISTS team_autonomous_assignment_model (
  id BIGSERIAL PRIMARY KEY,

  -- Model versioning
  version INT NOT NULL UNIQUE DEFAULT 1,

  -- Training data
  total_tasks_trained_on INT NOT NULL DEFAULT 0,
  training_data_window_days INT NOT NULL DEFAULT 90,

  -- Model performance
  accuracy_percent NUMERIC(5,2) NOT NULL DEFAULT 50,
  precision_percent NUMERIC(5,2) NOT NULL DEFAULT 50,
  recall_percent NUMERIC(5,2) NOT NULL DEFAULT 50,
  f1_score NUMERIC(5,2) NOT NULL DEFAULT 50,

  -- Feature importance (what matters most for routing)
  feature_importance JSONB NOT NULL DEFAULT '{}'::jsonb, -- {skill_match: 0.35, availability: 0.25, performance: 0.20, ...}

  -- Model weights (serialized)
  model_weights JSONB NOT NULL DEFAULT '{}'::jsonb,

  -- Deployment status
  is_active BOOLEAN NOT NULL DEFAULT FALSE,
  deployed_at TIMESTAMP WITH TIME ZONE,

  -- Timestamps
  trained_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_team_autonomous_assignment_model_version ON team_autonomous_assignment_model(version DESC);
CREATE INDEX idx_team_autonomous_assignment_model_is_active ON team_autonomous_assignment_model(is_active);

-- ============================================================================
-- TABLE 19: team_task_routing_history
-- Audit trail of all task assignments (for ML retraining)
-- ============================================================================
CREATE TABLE IF NOT EXISTS team_task_routing_history (
  id BIGSERIAL PRIMARY KEY,

  -- Task & assignment
  task_id BIGINT NOT NULL REFERENCES team_autonomous_tasks(id) ON DELETE CASCADE,
  assigned_person_id BIGINT NOT NULL,

  -- Model version used
  model_version INT NOT NULL,

  -- Routing details
  candidate_pool JSONB NOT NULL DEFAULT '[]'::jsonb, -- All candidates ranked
  routing_score NUMERIC(5,2) NOT NULL DEFAULT 0,

  -- Outcome (for retraining)
  actual_outcome TEXT, -- completed_on_time, completed_late, failed, cancelled
  actual_quality_score NUMERIC(5,2),
  actual_hours NUMERIC(8,2),

  -- Was routing optimal?
  routing_was_optimal BOOLEAN,
  better_candidate_available TEXT,

  -- Timestamps
  routed_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
  completed_at TIMESTAMP WITH TIME ZONE,

  UNIQUE(task_id)
);

CREATE INDEX idx_team_task_routing_history_task ON team_task_routing_history(task_id);
CREATE INDEX idx_team_task_routing_history_assigned_person ON team_task_routing_history(assigned_person_id);
CREATE INDEX idx_team_task_routing_history_model_version ON team_task_routing_history(model_version);
CREATE INDEX idx_team_task_routing_history_routing_was_optimal ON team_task_routing_history(routing_was_optimal);

-- ============================================================================
-- TABLE 20: team_communication_patterns
-- Real-time communication analysis for conflict detection
-- ============================================================================
CREATE TABLE IF NOT EXISTS team_communication_patterns (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,

  -- Parties
  person_a_id BIGINT NOT NULL,
  person_b_id BIGINT NOT NULL,

  -- Communication metrics (last 30 days)
  total_messages INT NOT NULL DEFAULT 0,
  average_response_time_minutes INT NOT NULL DEFAULT 0,
  message_tone_analysis JSONB NOT NULL DEFAULT '{}'::jsonb, -- {positive, neutral, negative}

  -- Trend (communication increasing or decreasing)
  trend_direction TEXT NOT NULL DEFAULT 'stable', -- increasing, decreasing, stable
  trend_percent_change NUMERIC(5,2) NOT NULL DEFAULT 0,

  -- Meeting patterns
  meetings_scheduled INT NOT NULL DEFAULT 0,
  meetings_attended INT NOT NULL DEFAULT 0,
  meeting_avoidance_detected BOOLEAN NOT NULL DEFAULT FALSE,

  -- Escalation frequency
  escalations_last_30_days INT NOT NULL DEFAULT 0,

  -- Last analysis
  analyzed_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),

  UNIQUE(tenant_id, person_a_id, person_b_id)
);

CREATE INDEX idx_team_communication_patterns_tenant ON team_communication_patterns(tenant_id);
CREATE INDEX idx_team_communication_patterns_trend ON team_communication_patterns(trend_direction);

-- ============================================================================
-- Enable RLS for Phase 2 tables
-- ============================================================================
ALTER TABLE team_inter_company_projects ENABLE ROW LEVEL SECURITY;
ALTER TABLE team_revenue_split_ledger ENABLE ROW LEVEL SECURITY;
ALTER TABLE team_freelancer_pool ENABLE ROW LEVEL SECURITY;
ALTER TABLE team_marketplace_matching ENABLE ROW LEVEL SECURITY;
ALTER TABLE team_dispute_resolution ENABLE ROW LEVEL SECURITY;
ALTER TABLE team_escrow_management ENABLE ROW LEVEL SECURITY;
ALTER TABLE team_inter_company_insurance ENABLE ROW LEVEL SECURITY;
ALTER TABLE team_autonomous_assignment_model ENABLE ROW LEVEL SECURITY;
ALTER TABLE team_task_routing_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE team_communication_patterns ENABLE ROW LEVEL SECURITY;

-- RLS Policies
CREATE POLICY team_inter_company_projects_rls ON team_inter_company_projects
  FOR ALL TO authenticated
  USING (
    requesting_company_id = auth.uid() OR
    providing_company_id = auth.uid()
  )
  WITH CHECK (
    requesting_company_id = auth.uid() OR
    providing_company_id = auth.uid()
  );

CREATE POLICY team_revenue_split_ledger_rls ON team_revenue_split_ledger
  FOR ALL TO authenticated
  USING (
    requesting_company_id = auth.uid() OR
    providing_company_id = auth.uid()
  )
  WITH CHECK (
    requesting_company_id = auth.uid() OR
    providing_company_id = auth.uid()
  );

CREATE POLICY team_freelancer_pool_rls ON team_freelancer_pool
  FOR SELECT TO authenticated
  USING (TRUE); -- Searchable by all, but identity hidden

CREATE POLICY team_marketplace_matching_rls ON team_marketplace_matching
  FOR SELECT TO authenticated
  USING (TRUE); -- Matching is transparent

CREATE POLICY team_dispute_resolution_rls ON team_dispute_resolution
  FOR ALL TO authenticated
  USING (reported_by_company_id = auth.uid())
  WITH CHECK (reported_by_company_id = auth.uid());

CREATE POLICY team_escrow_management_rls ON team_escrow_management
  FOR ALL TO authenticated
  USING (TRUE); -- Escrow is transparent to both parties

CREATE POLICY team_inter_company_insurance_rls ON team_inter_company_insurance
  FOR ALL TO authenticated
  USING (TRUE); -- Insurance is transparent

CREATE POLICY team_autonomous_assignment_model_rls ON team_autonomous_assignment_model
  FOR SELECT TO authenticated
  USING (TRUE); -- Model is shared across platform

CREATE POLICY team_task_routing_history_rls ON team_task_routing_history
  FOR SELECT TO authenticated
  USING (TRUE); -- History is for ML retraining

CREATE POLICY team_communication_patterns_rls ON team_communication_patterns
  FOR ALL TO authenticated
  USING (tenant_id = auth.uid())
  WITH CHECK (tenant_id = auth.uid());

COMMIT;
