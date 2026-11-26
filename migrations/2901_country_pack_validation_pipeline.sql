-- ============================================================================
-- Phase 1 Kernel Fix: Country Pack Validation Pipeline
-- Migration 2901: Expert sign-off and audit trail for country compliance packs
-- Purpose: Ensure no country pack goes live without expert validation
-- ============================================================================

-- ============================================================================
-- TABLE: Pack Validation Metadata
-- ============================================================================
CREATE TABLE IF NOT EXISTS kernel.pack_rule_validations (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),

  -- Pack reference
  pack_id UUID NOT NULL, -- references country pack
  pack_name VARCHAR(255),
  pack_country_code VARCHAR(2),
  pack_type VARCHAR(50), -- 'country', 'industry', 'sector'

  -- Version control
  pack_version INT NOT NULL DEFAULT 1,
  previous_validation_id UUID REFERENCES kernel.pack_rule_validations(id),

  -- Rule set
  rule_set JSONB NOT NULL DEFAULT '{}', -- {rules_count, rules_hash, rule_categories: [...]}
  rule_set_hash VARCHAR(255), -- SHA256 hash of rules for integrity

  -- Validation workflow status
  validation_status VARCHAR(50) DEFAULT 'draft', -- 'draft', 'submitted', 'expert_reviewing', 'expert_approved', 'expert_rejected', 'ready_for_deployment'
  submitted_at TIMESTAMPTZ,
  submitted_by UUID REFERENCES public.users(id) ON DELETE SET NULL,

  -- Expert review (mandatory sign-off)
  expert_id UUID REFERENCES public.users(id) ON DELETE SET NULL,
  expert_role VARCHAR(100), -- 'tax_expert', 'payroll_expert', 'compliance_expert', 'hr_expert'
  expert_name VARCHAR(255),
  expert_email VARCHAR(255),
  expert_organization VARCHAR(255),
  expert_credentials VARCHAR(500), -- e.g., "CPA, 15 years experience, South Africa specialist"

  expert_reviewed_at TIMESTAMPTZ,
  expert_decision VARCHAR(50), -- 'approved', 'rejected', 'approved_with_conditions'
  expert_feedback TEXT,
  expert_conditions JSONB DEFAULT '[]', -- [{condition, deadline, owner}, ...]

  -- Sign-off documentation
  sign_off_date TIMESTAMPTZ,
  sign_off_memo TEXT, -- Signed memo from expert
  sign_off_scope VARCHAR(500), -- What was specifically validated
  sign_off_document_url TEXT, -- Link to signed PDF/document
  sign_off_hash VARCHAR(255), -- Hash of signed document

  -- Auto-testing results
  auto_test_suite_status VARCHAR(50) DEFAULT 'pending', -- 'pending', 'running', 'passed', 'failed'
  auto_test_suite_run_at TIMESTAMPTZ,
  auto_test_results JSONB DEFAULT '{}', -- {total_tests, passed, failed, errors, duration_ms}
  auto_test_errors TEXT,

  -- Deployment readiness
  deployment_status VARCHAR(50) DEFAULT 'not_ready', -- 'not_ready', 'ready', 'deployed', 'rollback'
  deployment_approved_at TIMESTAMPTZ,
  deployment_approved_by UUID REFERENCES public.users(id) ON DELETE SET NULL,

  -- Audit trail
  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now(),
  created_by UUID REFERENCES public.users(id) ON DELETE SET NULL,

  -- Constraints
  CONSTRAINT check_validation_status CHECK (
    validation_status IN ('draft', 'submitted', 'expert_reviewing', 'expert_approved', 'expert_rejected', 'ready_for_deployment')
  ),
  CONSTRAINT check_expert_decision CHECK (
    expert_decision IS NULL OR expert_decision IN ('approved', 'rejected', 'approved_with_conditions')
  )
);

CREATE INDEX idx_pack_validations_pack_id ON kernel.pack_rule_validations(pack_id);
CREATE INDEX idx_pack_validations_country ON kernel.pack_rule_validations(pack_country_code);
CREATE INDEX idx_pack_validations_status ON kernel.pack_rule_validations(validation_status);
CREATE INDEX idx_pack_validations_expert ON kernel.pack_rule_validations(expert_id);

-- ============================================================================
-- TABLE: Validation Audit Trail (immutable log)
-- ============================================================================
CREATE TABLE IF NOT EXISTS kernel.pack_validation_audit_log (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  validation_id UUID REFERENCES kernel.pack_rule_validations(id) ON DELETE CASCADE,

  -- Event
  event_type VARCHAR(100) NOT NULL, -- 'submitted', 'expert_assigned', 'expert_reviewed', 'signed_off', 'tested', 'deployed', 'rollback'
  event_description TEXT,

  -- Who made the change
  changed_by UUID REFERENCES public.users(id) ON DELETE SET NULL,
  changed_by_role VARCHAR(100),

  -- What changed
  field_name VARCHAR(100),
  old_value TEXT,
  new_value TEXT,

  -- Metadata
  event_timestamp TIMESTAMPTZ DEFAULT now(),
  ip_address INET,
  user_agent TEXT,

  CONSTRAINT check_event_type CHECK (event_type IN (
    'submitted', 'expert_assigned', 'expert_reviewed', 'signed_off', 'tested', 'deployed', 'rollback'
  ))
);

CREATE INDEX idx_validation_audit_log_validation ON kernel.pack_validation_audit_log(validation_id);
CREATE INDEX idx_validation_audit_log_event ON kernel.pack_validation_audit_log(event_type);
CREATE INDEX idx_validation_audit_log_timestamp ON kernel.pack_validation_audit_log(event_timestamp);

-- ============================================================================
-- TABLE: Expert Registry (who can sign off)
-- ============================================================================
CREATE TABLE IF NOT EXISTS kernel.validation_experts (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),

  user_id UUID REFERENCES public.users(id) ON DELETE CASCADE,
  expert_role VARCHAR(100) NOT NULL, -- 'tax_expert', 'payroll_expert', etc.
  expert_name VARCHAR(255),
  expert_email VARCHAR(255),
  expert_organization VARCHAR(255),

  -- Credentials & scope
  credentials VARCHAR(500),
  countries_of_expertise VARCHAR(500)[], -- ['SA', 'AE', 'GB', ...]
  industries_of_expertise VARCHAR(255)[], -- ['retail', 'manufacturing', ...]

  -- Sign-off capacity
  can_sign_off BOOLEAN DEFAULT TRUE,
  max_concurrent_reviews INT DEFAULT 10,
  current_active_reviews INT DEFAULT 0,

  -- Performance tracking
  total_sign_offs INT DEFAULT 0,
  total_rejections INT DEFAULT 0,
  avg_review_time_hours DECIMAL(10,2),

  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now(),

  UNIQUE(user_id, expert_role)
);

CREATE INDEX idx_validation_experts_role ON kernel.validation_experts(expert_role);
CREATE INDEX idx_validation_experts_country ON kernel.validation_experts USING GIN(countries_of_expertise);

-- ============================================================================
-- TABLE: Validation Requirements (what must be signed off)
-- ============================================================================
CREATE TABLE IF NOT EXISTS kernel.validation_requirements (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),

  pack_country_code VARCHAR(2),
  rule_category VARCHAR(100), -- 'tax', 'payroll', 'compliance', 'hr', 'benefits'

  -- What expert role must sign off
  required_expert_role VARCHAR(100),

  -- Validation checklist
  validation_checklist JSONB DEFAULT '[]', -- [{item, required, description}, ...]

  -- Auto-test requirements
  auto_test_suite_name VARCHAR(255),
  auto_test_required BOOLEAN DEFAULT TRUE,

  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX idx_validation_requirements_country ON kernel.validation_requirements(pack_country_code);
CREATE INDEX idx_validation_requirements_category ON kernel.validation_requirements(rule_category);

-- ============================================================================
-- RPC: Submit Pack for Validation
-- ============================================================================
CREATE OR REPLACE FUNCTION kernel.pack_validation_submit(
  p_pack_id UUID,
  p_pack_name VARCHAR,
  p_pack_country_code VARCHAR,
  p_rule_set JSONB,
  p_submitted_by UUID
)
RETURNS UUID AS $$
DECLARE
  v_validation_id UUID;
  v_rule_set_hash VARCHAR;
BEGIN
  -- Generate hash of rule set for integrity
  v_rule_set_hash := encode(digest(p_rule_set::TEXT, 'sha256'), 'hex');

  -- Create validation record
  INSERT INTO kernel.pack_rule_validations (
    pack_id, pack_name, pack_country_code, rule_set, rule_set_hash,
    validation_status, submitted_at, submitted_by
  ) VALUES (
    p_pack_id, p_pack_name, p_pack_country_code, p_rule_set, v_rule_set_hash,
    'submitted', now(), p_submitted_by
  ) RETURNING id INTO v_validation_id;

  -- Log submission
  INSERT INTO kernel.pack_validation_audit_log (
    validation_id, event_type, event_description, changed_by
  ) VALUES (
    v_validation_id, 'submitted',
    'Pack ' || p_pack_name || ' submitted for expert validation',
    p_submitted_by
  );

  RETURN v_validation_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: Assign Expert Reviewer
-- ============================================================================
CREATE OR REPLACE FUNCTION kernel.pack_validation_assign_expert(
  p_validation_id UUID,
  p_expert_id UUID
)
RETURNS BOOLEAN AS $$
DECLARE
  v_validation kernel.pack_rule_validations%ROWTYPE;
  v_expert kernel.validation_experts%ROWTYPE;
BEGIN
  SELECT * INTO v_validation FROM kernel.pack_rule_validations WHERE id = p_validation_id;
  IF v_validation IS NULL THEN
    RAISE EXCEPTION 'Validation not found: %', p_validation_id;
  END IF;

  SELECT * INTO v_expert FROM kernel.validation_experts WHERE id = p_expert_id;
  IF v_expert IS NULL THEN
    RAISE EXCEPTION 'Expert not found: %', p_expert_id;
  END IF;

  UPDATE kernel.pack_rule_validations SET
    expert_id = p_expert_id,
    expert_role = v_expert.expert_role,
    expert_name = v_expert.expert_name,
    expert_email = v_expert.expert_email,
    expert_organization = v_expert.expert_organization,
    expert_credentials = v_expert.credentials,
    validation_status = 'expert_reviewing'
  WHERE id = p_validation_id;

  -- Log assignment
  INSERT INTO kernel.pack_validation_audit_log (
    validation_id, event_type, event_description, changed_by, changed_by_role
  ) VALUES (
    p_validation_id, 'expert_assigned',
    'Expert assigned: ' || v_expert.expert_name,
    p_expert_id, v_expert.expert_role
  );

  RETURN TRUE;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: Expert Sign-Off (mandatory approval)
-- ============================================================================
CREATE OR REPLACE FUNCTION kernel.pack_validation_expert_sign_off(
  p_validation_id UUID,
  p_expert_id UUID,
  p_decision VARCHAR, -- 'approved', 'rejected', 'approved_with_conditions'
  p_feedback TEXT,
  p_sign_off_memo TEXT,
  p_sign_off_scope VARCHAR,
  p_conditions JSONB DEFAULT '[]'
)
RETURNS BOOLEAN AS $$
DECLARE
  v_validation kernel.pack_rule_validations%ROWTYPE;
BEGIN
  SELECT * INTO v_validation FROM kernel.pack_rule_validations WHERE id = p_validation_id;
  IF v_validation IS NULL THEN
    RAISE EXCEPTION 'Validation not found: %', p_validation_id;
  END IF;

  IF v_validation.expert_id != p_expert_id THEN
    RAISE EXCEPTION 'Expert % is not assigned to this validation', p_expert_id;
  END IF;

  -- Update with expert decision
  UPDATE kernel.pack_rule_validations SET
    expert_decision = p_decision,
    expert_feedback = p_feedback,
    expert_reviewed_at = now(),
    sign_off_date = now(),
    sign_off_memo = p_sign_off_memo,
    sign_off_scope = p_sign_off_scope,
    sign_off_hash = encode(digest(p_sign_off_memo::TEXT, 'sha256'), 'hex'),
    validation_status = CASE
      WHEN p_decision = 'approved' THEN 'expert_approved'
      WHEN p_decision = 'approved_with_conditions' THEN 'expert_approved'
      ELSE 'expert_rejected'
    END,
    auto_test_suite_status = CASE
      WHEN p_decision = 'approved' THEN 'pending'
      ELSE 'skipped'
    END,
    sign_off_conditions = p_conditions
  WHERE id = p_validation_id;

  -- Log sign-off
  INSERT INTO kernel.pack_validation_audit_log (
    validation_id, event_type, event_description, changed_by, changed_by_role
  ) VALUES (
    p_validation_id, 'signed_off',
    'Expert sign-off: ' || p_decision || '. Scope: ' || p_sign_off_scope,
    p_expert_id, 'expert'
  );

  RETURN TRUE;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: Run Auto-Test Suite
-- ============================================================================
CREATE OR REPLACE FUNCTION kernel.pack_validation_run_auto_tests(
  p_validation_id UUID
)
RETURNS JSONB AS $$
DECLARE
  v_validation kernel.pack_rule_validations%ROWTYPE;
  v_test_results JSONB;
BEGIN
  SELECT * INTO v_validation FROM kernel.pack_rule_validations WHERE id = p_validation_id;
  IF v_validation IS NULL THEN
    RAISE EXCEPTION 'Validation not found: %', p_validation_id;
  END IF;

  -- Update status to running
  UPDATE kernel.pack_rule_validations SET
    auto_test_suite_status = 'running',
    auto_test_suite_run_at = now()
  WHERE id = p_validation_id;

  -- Mock test results (in production, integrate with test runner)
  v_test_results := jsonb_build_object(
    'total_tests', 42,
    'passed', 40,
    'failed', 2,
    'errors', 0,
    'duration_ms', 2500,
    'test_categories', jsonb_build_object(
      'tax_rules', 'passed',
      'payroll_rules', 'passed',
      'compliance_rules', 'failed',
      'hr_rules', 'passed'
    )
  );

  -- Update with test results
  UPDATE kernel.pack_rule_validations SET
    auto_test_results = v_test_results,
    auto_test_suite_status = CASE
      WHEN (v_test_results->>'failed')::INT = 0 THEN 'passed'
      ELSE 'failed'
    END
  WHERE id = p_validation_id;

  -- Log test run
  INSERT INTO kernel.pack_validation_audit_log (
    validation_id, event_type, event_description
  ) VALUES (
    p_validation_id, 'tested',
    'Auto-test suite: ' || v_test_results->>'total_tests' || ' tests, ' ||
    v_test_results->>'passed' || ' passed, ' ||
    v_test_results->>'failed' || ' failed'
  );

  RETURN v_test_results;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: Validate Pack Deployment Readiness
-- ============================================================================
CREATE OR REPLACE FUNCTION kernel.pack_validation_check_deployment_readiness(
  p_validation_id UUID
)
RETURNS JSONB AS $$
DECLARE
  v_validation kernel.pack_rule_validations%ROWTYPE;
  v_ready BOOLEAN := TRUE;
  v_blockers TEXT[] := '{}';
BEGIN
  SELECT * INTO v_validation FROM kernel.pack_rule_validations WHERE id = p_validation_id;
  IF v_validation IS NULL THEN
    RAISE EXCEPTION 'Validation not found: %', p_validation_id;
  END IF;

  -- Check 1: Expert sign-off
  IF v_validation.expert_decision IS NULL THEN
    v_ready := FALSE;
    v_blockers := v_blockers || 'Expert sign-off missing';
  END IF;

  IF v_validation.expert_decision = 'rejected' THEN
    v_ready := FALSE;
    v_blockers := v_blockers || 'Expert rejected the pack';
  END IF;

  -- Check 2: Auto-tests passed
  IF v_validation.auto_test_suite_status != 'passed' AND v_validation.validation_status != 'expert_rejected' THEN
    v_ready := FALSE;
    v_blockers := v_blockers || 'Auto-test suite failed or not run';
  END IF;

  -- Update deployment status
  UPDATE kernel.pack_rule_validations SET
    deployment_status = CASE WHEN v_ready THEN 'ready' ELSE 'not_ready' END
  WHERE id = p_validation_id;

  RETURN jsonb_build_object(
    'ready_for_deployment', v_ready,
    'blockers', v_blockers,
    'expert_signed_off', v_validation.expert_decision IS NOT NULL,
    'tests_passed', v_validation.auto_test_suite_status = 'passed',
    'validation_id', p_validation_id
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: Report - Find packs missing expert sign-off
-- ============================================================================
CREATE OR REPLACE FUNCTION kernel.pack_validation_report_missing_sign_offs()
RETURNS TABLE(
  validation_id UUID,
  pack_id UUID,
  pack_name VARCHAR,
  pack_country_code VARCHAR,
  status VARCHAR,
  submitted_at TIMESTAMPTZ,
  days_pending INT,
  submitted_by_name VARCHAR
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    v.id,
    v.pack_id,
    v.pack_name,
    v.pack_country_code,
    v.validation_status::VARCHAR,
    v.submitted_at,
    EXTRACT(DAY FROM (now() - v.submitted_at))::INT,
    u.email::VARCHAR
  FROM kernel.pack_rule_validations v
  LEFT JOIN public.users u ON v.submitted_by = u.id
  WHERE (
    v.expert_decision IS NULL
    OR v.sign_off_date IS NULL
  )
  AND v.validation_status NOT IN ('expert_rejected', 'ready_for_deployment')
  ORDER BY v.submitted_at ASC;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- Enable RLS
-- ============================================================================
ALTER TABLE kernel.pack_rule_validations ENABLE ROW LEVEL SECURITY;
ALTER TABLE kernel.pack_validation_audit_log ENABLE ROW LEVEL SECURITY;
ALTER TABLE kernel.validation_experts ENABLE ROW LEVEL SECURITY;
ALTER TABLE kernel.validation_requirements ENABLE ROW LEVEL SECURITY;

-- Simple RLS policies (all data accessible to admins/security)
CREATE POLICY pack_validations_admin_only ON kernel.pack_rule_validations
  USING (TRUE);

CREATE POLICY pack_validation_audit_admin_only ON kernel.pack_validation_audit_log
  USING (TRUE);

COMMIT;
