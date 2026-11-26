-- CONTRACTS: AUDIT TRAIL & COMPLIANCE

-- ============================================================================
-- COMPLETE AUDIT TRAIL
-- ============================================================================

CREATE TABLE contracts.contract_audit_log (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id uuid NOT NULL,

  -- Entity
  entity_type TEXT NOT NULL CHECK (entity_type IN ('contract', 'obligation', 'revenue', 'amendment', 'dispute', 'negotiation', 'claim')) DEFAULT 'contract',
  entity_id uuid NOT NULL,

  -- Action
  action TEXT NOT NULL CHECK (action IN ('created', 'updated', 'approved', 'submitted', 'claimed', 'escalated', 'resolved', 'terminated', 'deleted')) DEFAULT 'updated',

  -- Changes
  field_changed TEXT,
  old_value TEXT,
  new_value TEXT,

  -- Metadata
  changed_by uuid,
  changed_at TIMESTAMP DEFAULT NOW(),
  change_reason TEXT,
  change_source TEXT, -- 'ui', 'api', 'automation', 'import'

  -- Context
  ip_address INET,
  user_agent TEXT,

  -- Status
  change_approved BOOLEAN,
  approved_by uuid,
  approved_at TIMESTAMP,

  created_at TIMESTAMP DEFAULT NOW()
);

CREATE INDEX idx_audit_entity ON contracts.contract_audit_log(entity_type, entity_id);
CREATE INDEX idx_audit_date ON contracts.contract_audit_log(changed_at DESC);
CREATE INDEX idx_audit_user ON contracts.contract_audit_log(changed_by);

-- ============================================================================
-- COMPLIANCE VIOLATIONS TRACKING
-- ============================================================================

CREATE TABLE contracts.compliance_violations (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  contract_id uuid NOT NULL REFERENCES contracts.contracts(id),

  -- Violation
  violation_type TEXT CHECK (violation_type IN ('policy_breach', 'regulatory_non_compliance', 'approval_missing', 'authority_exceeded', 'data_quality', 'audit_finding')) NOT NULL,
  violation_description TEXT NOT NULL,

  -- Severity
  severity TEXT CHECK (severity IN ('critical', 'major', 'minor')),

  -- Detection
  detected_date DATE,
  detected_by uuid,

  -- Resolution
  status TEXT CHECK (status IN ('open', 'acknowledged', 'remediation_in_progress', 'resolved', 'escalated')) DEFAULT 'open',
  remediation_plan TEXT,
  remediation_deadline DATE,

  -- Evidence
  supporting_documentation TEXT[], -- File refs

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- DATA QUALITY ASSURANCE
-- ============================================================================

CREATE TABLE contracts.data_quality_checks (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),

  -- Check definition
  check_type TEXT NOT NULL, -- 'completeness', 'accuracy', 'consistency', 'validity'
  check_description TEXT,

  -- Rules
  check_rule JSONB, -- How to validate

  -- Execution
  last_run_date TIMESTAMP,
  last_run_status TEXT CHECK (last_run_status IN ('passed', 'failed', 'warning')) DEFAULT 'passed',

  -- Results
  records_checked INTEGER,
  records_passed INTEGER,
  records_failed INTEGER,

  -- Trend
  pass_rate_trend DECIMAL(5,2), -- Change from prior run

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- REGULATORY COMPLIANCE TRACKING
-- ============================================================================

CREATE TABLE contracts.regulatory_compliance (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),

  -- Requirement
  regulation_name TEXT NOT NULL,
  jurisdiction TEXT,
  requirement_description TEXT,

  -- Applicability
  applicable_to_industries TEXT[], -- Which industries?
  applicable_contract_types TEXT[], -- Which types?

  -- Compliance status
  contracts_in_scope INTEGER,
  contracts_compliant INTEGER,
  compliance_pct DECIMAL(5,2) GENERATED ALWAYS AS (
    ROUND((contracts_compliant::DECIMAL / NULLIF(contracts_in_scope, 0)) * 100, 2)
  ) STORED,

  -- Deadline
  compliance_deadline DATE,

  -- Evidence
  compliance_evidence TEXT[], -- File refs, audit reports

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- ACCESS CONTROL & SEGREGATION OF DUTIES
-- ============================================================================

CREATE TABLE contracts.access_controls (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id uuid NOT NULL,

  -- Role
  role_name TEXT NOT NULL,
  role_description TEXT,

  -- Permissions
  can_create_contracts BOOLEAN DEFAULT false,
  can_approve_contracts BOOLEAN DEFAULT false,
  can_claim_revenue BOOLEAN DEFAULT false,
  can_escalate_disputes BOOLEAN DEFAULT false,
  can_view_all_contracts BOOLEAN DEFAULT false,
  can_delete_records BOOLEAN DEFAULT false,

  -- Constraints
  can_only_view_own_company BOOLEAN DEFAULT true,
  can_only_edit_draft_contracts BOOLEAN DEFAULT true,

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- SEGREGATION OF DUTIES VIOLATIONS
-- ============================================================================

CREATE TABLE contracts.sod_violations_detected (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),

  -- Violation
  violation_type TEXT CHECK (violation_type IN ('dual_approval', 'created_and_approved_by_same', 'claimed_own_revenue', 'deleted_own_records')) NOT NULL,

  -- Details
  user_id uuid,
  entity_type TEXT,
  entity_id uuid,

  violation_date TIMESTAMP DEFAULT NOW(),

  -- Status
  violation_status TEXT CHECK (violation_status IN ('open', 'reviewed', 'approved_exception', 'escalated')) DEFAULT 'open',
  reviewed_by uuid,
  reviewed_at TIMESTAMP,

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- CONTRACT REVIEW & APPROVAL WORKFLOW
-- ============================================================================

CREATE TABLE contracts.contract_review_workflow (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  contract_id uuid NOT NULL REFERENCES contracts.contracts(id),

  -- Workflow status
  current_step INTEGER,
  current_step_name TEXT,
  total_steps INTEGER,

  -- Reviews pending
  pending_reviewers TEXT[], -- Emails/names
  reviews_completed JSONB, -- [{reviewer, approved, comments, completed_at}, ...]

  -- Timing
  submitted_for_review_on DATE,
  expected_completion_date DATE,
  actual_completion_date DATE,

  -- Status
  workflow_status TEXT CHECK (workflow_status IN ('pending', 'in_progress', 'approved', 'rejected', 'cancelled')) DEFAULT 'pending',

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- REGULATORY REPORTING
-- ============================================================================

CREATE TABLE contracts.regulatory_reports_generated (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id uuid NOT NULL,

  -- Report
  report_type TEXT NOT NULL, -- 'sox_compliance', 'data_protection', 'export_control', 'sanctions_screening'
  report_period TEXT,
  report_date DATE DEFAULT CURRENT_DATE,

  -- Content
  report_summary TEXT,
  report_findings JSONB,
  report_recommendations TEXT[],

  -- Status
  report_status TEXT CHECK (report_status IN ('draft', 'final', 'submitted', 'archived')) DEFAULT 'draft',
  submitted_to TEXT, -- Regulator name
  submitted_date DATE,

  created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- GRANT PERMISSIONS
-- ============================================================================

GRANT SELECT, INSERT ON contracts.contract_audit_log TO authenticated;
GRANT SELECT, INSERT ON contracts.compliance_violations TO authenticated;
GRANT SELECT ON contracts.regulatory_compliance TO authenticated;
GRANT SELECT, INSERT, UPDATE ON contracts.contract_review_workflow TO authenticated;

-- ============================================================================
-- FINAL INDEXES FOR PERFORMANCE
-- ============================================================================

CREATE INDEX idx_contracts_risk_score ON contracts.contracts(risk_score);
CREATE INDEX idx_contracts_margin ON contracts.contracts(margin_impact);
CREATE INDEX idx_obligations_days_overdue ON contracts.contract_obligations(due_date);
CREATE INDEX idx_revenue_unclaimed_status ON contracts.revenue_opportunities(status) WHERE status IN ('potential', 'tracked');
CREATE INDEX idx_counterparty_risk_level ON contracts.counterparty_risk_signals(risk_level);
CREATE INDEX idx_breach_forecast_probability ON contracts.counterparty_breach_forecast(payment_breach_probability DESC);
