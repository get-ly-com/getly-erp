-- TAX OS - AUTONOMOUS BATCH ENGINE
-- Continuous optimization, learning, pattern updates

CREATE TABLE tax_os.batch_job_runs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),

  job_type TEXT NOT NULL, -- "strategy_generation", "benchmark_update", "audit_risk_refresh", "forecast_refresh", "pattern_learning"
  status TEXT DEFAULT 'pending', -- "pending", "running", "completed", "failed"

  -- Scope
  scope_type TEXT, -- "all_tenants", "tenant", "company", "industry", "jurisdiction"
  scope_id UUID,

  -- Execution
  started_at TIMESTAMP,
  completed_at TIMESTAMP,
  duration_seconds INTEGER,

  -- Results
  records_processed INTEGER,
  records_updated INTEGER,
  errors INTEGER,

  -- Logging
  error_details JSONB,
  summary JSONB, -- {"recommendations_generated": 125, "patterns_identified": 8, ...}

  created_at TIMESTAMP DEFAULT now()
);

-- Strategy generation history (tracks continuous optimization)
CREATE TABLE tax_os.strategy_generation_runs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  batch_job_id UUID REFERENCES tax_os.batch_job_runs(id),

  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Run metadata
  run_number INTEGER,
  run_date DATE,

  -- What was analyzed
  transactions_analyzed INTEGER,
  time_period_days INTEGER,

  -- Recommendations generated
  new_recommendations_count INTEGER,
  total_potential_savings NUMERIC(15,2),
  avg_confidence NUMERIC(3,2),

  -- Quality metrics
  accepted_rate NUMERIC(5,2), -- % of recommendations accepted by user
  actual_roi_vs_predicted NUMERIC(5,2), -- After execution

  created_at TIMESTAMP DEFAULT now()
);

-- Pattern learning (what works in which contexts)
CREATE TABLE tax_os.pattern_learning_log (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),

  pattern_category TEXT NOT NULL, -- "structure_effectiveness", "deduction_acceptance", "audit_exposure", "savings_realization"
  pattern_name TEXT,

  -- Context
  industry_code TEXT,
  jurisdiction TEXT,
  company_size_range TEXT,

  -- Pattern data
  success_rate NUMERIC(5,2), -- % of times this pattern worked
  avg_financial_impact NUMERIC(15,2),
  audit_risk NUMERIC(3,2),

  -- Confidence
  sample_size INTEGER,
  confidence_score NUMERIC(3,2),

  -- Learning metrics
  prediction_accuracy NUMERIC(5,2), -- How well we predict outcomes
  updated_at TIMESTAMP DEFAULT now(),

  created_at TIMESTAMP DEFAULT now()
);

-- Continuous pattern update queue
CREATE TABLE tax_os.pattern_update_queue (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),

  pattern_id UUID REFERENCES tax_os.pattern_learning_log(id),

  -- Update reason
  update_type TEXT, -- "new_data", "user_feedback", "outcome_validation"

  -- New data
  new_outcome_data JSONB,
  actual_vs_predicted JSONB,

  processed BOOLEAN DEFAULT false,
  processed_at TIMESTAMP,

  created_at TIMESTAMP DEFAULT now()
);

-- Autonomous optimization decision log (what the system did)
CREATE TABLE tax_os.autonomous_actions_log (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Action
  action_type TEXT NOT NULL, -- "routing_decision", "timing_recommendation", "structure_proposal"

  -- Context
  transaction_id UUID,
  transaction_amount NUMERIC(15,2),
  transaction_date DATE,

  -- Decision
  decision JSONB, -- Detailed decision data
  confidence NUMERIC(3,2),

  -- Outcome
  user_accepted BOOLEAN,
  actual_outcome JSONB,
  predicted_savings NUMERIC(15,2),
  actual_savings NUMERIC(15,2),

  created_at TIMESTAMP DEFAULT now()
);

-- Continuous compliance monitoring
CREATE TABLE tax_os.compliance_monitoring_checks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  batch_job_id UUID REFERENCES tax_os.batch_job_runs(id),

  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  check_type TEXT NOT NULL, -- "threshold_breach", "filing_deadline", "audit_exposure", "regulation_change"

  -- Details
  jurisdiction TEXT,
  rule_or_regulation TEXT,

  -- Findings
  issue_found BOOLEAN,
  issue_description TEXT,
  severity TEXT, -- "low", "medium", "high", "critical"

  -- Recommended action
  recommended_remediation TEXT,

  checked_at TIMESTAMP DEFAULT now(),
  created_at TIMESTAMP DEFAULT now()
);

-- ============================================================================
-- INDEXES
-- ============================================================================

CREATE INDEX idx_batch_job_runs_status ON tax_os.batch_job_runs(status, created_at DESC);
CREATE INDEX idx_strategy_gen_runs_company ON tax_os.strategy_generation_runs(tenant_id, company_id);
CREATE INDEX idx_pattern_learning_industry ON tax_os.pattern_learning_log(industry_code, jurisdiction);
CREATE INDEX idx_autonomous_actions_company ON tax_os.autonomous_actions_log(tenant_id, company_id);
CREATE INDEX idx_compliance_checks_company ON tax_os.compliance_monitoring_checks(tenant_id, company_id);

-- Enable RLS
ALTER TABLE tax_os.batch_job_runs ENABLE ROW LEVEL SECURITY;
ALTER TABLE tax_os.strategy_generation_runs ENABLE ROW LEVEL SECURITY;
ALTER TABLE tax_os.pattern_learning_log ENABLE ROW LEVEL SECURITY;
ALTER TABLE tax_os.autonomous_actions_log ENABLE ROW LEVEL SECURITY;
ALTER TABLE tax_os.compliance_monitoring_checks ENABLE ROW LEVEL SECURITY;

COMMENT ON TABLE tax_os.batch_job_runs IS 'Continuous batch job execution for tax optimization and learning';
