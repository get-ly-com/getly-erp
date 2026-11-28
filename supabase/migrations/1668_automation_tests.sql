-- Migration 1668: Automation Tests
-- Safe testing of workflows before production activation

CREATE TYPE automation.test_scenario AS ENUM (
  'happy_path',
  'edge_case',
  'error_handling',
  'boundary_condition',
  'retry_scenario',
  'approval_rejection',
  'timeout_scenario'
);

CREATE TYPE automation.test_result_status AS ENUM (
  'passed',
  'failed',
  'inconclusive',
  'blocked',
  'manual_verification_required'
);

-- Automation Tests: safe testing before production activation
CREATE TABLE automation.automation_tests (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  workflow_id BIGINT NOT NULL REFERENCES automation.automation_workflows(id) ON DELETE CASCADE,
  created_by UUID NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,

  -- Test scenario and data
  test_scenario automation.test_scenario NOT NULL,
  test_name TEXT NOT NULL,
  test_description TEXT,

  -- Test data (synthetic data to run workflow against)
  test_data_json JSONB NOT NULL DEFAULT '{}'::jsonb,
  -- {invoice_id, days_overdue: 35, customer_email: 'test@example.com', ...}

  -- Expected outcomes
  expected_outcome_json JSONB NOT NULL DEFAULT '{}'::jsonb,
  -- {actions_executed: ['send_email', 'create_task'], email_sent: true, recipient: 'test@example.com', ...}

  -- Actual outcomes
  actual_outcome_json JSONB NOT NULL DEFAULT '{}'::jsonb,

  -- Test result
  passed BOOLEAN,
  result_status automation.test_result_status DEFAULT 'manual_verification_required',
  error_message TEXT,

  -- Execution details
  execution_start_at TIMESTAMP,
  execution_end_at TIMESTAMP,
  execution_duration_ms INT,

  -- Actions that would have been executed
  simulated_actions_json JSONB NOT NULL DEFAULT '[]'::jsonb,
  -- [{type: 'send_email', to: 'test@example.com', template: 'overdue_reminder', status: 'would_execute'}, ...]

  -- Manual verification
  manually_verified BOOLEAN DEFAULT false,
  verified_by UUID REFERENCES auth.users(id),
  verified_at TIMESTAMP,
  verification_notes TEXT,

  -- Versioning for retest on workflow update
  workflow_version_at_test INT,
  retest_required BOOLEAN DEFAULT false,

  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now(),

  CONSTRAINT test_name_not_empty CHECK (LENGTH(TRIM(test_name)) > 0)
);

CREATE INDEX idx_tests_workflow_id ON automation.automation_tests(workflow_id);
CREATE INDEX idx_tests_tenant_id ON automation.automation_tests(tenant_id);
CREATE INDEX idx_tests_created_by ON automation.automation_tests(created_by);
CREATE INDEX idx_tests_result_status ON automation.automation_tests(tenant_id, result_status);
CREATE INDEX idx_tests_created_at ON automation.automation_tests(tenant_id, created_at DESC);

-- Enable RLS
ALTER TABLE automation.automation_tests ENABLE ROW LEVEL SECURITY;

-- Policies: users can only see/manage their own tenant's tests
CREATE POLICY "tests_tenant_isolation" ON automation.automation_tests
  FOR ALL USING (tenant_id = auth.jwt() ->> 'tenant_id'::text OR auth.jwt() ->> 'role'::text = 'admin');

CREATE POLICY "tests_insert" ON automation.automation_tests
  FOR INSERT WITH CHECK (
    tenant_id = auth.jwt() ->> 'tenant_id'::text
    AND created_by = auth.uid()
  );

-- Grant permissions
GRANT SELECT, INSERT, UPDATE ON automation.automation_tests TO authenticated;

-- Function to compare expected vs actual outcomes
CREATE OR REPLACE FUNCTION automation.compare_test_outcomes(
  p_expected JSONB,
  p_actual JSONB
)
RETURNS TABLE (
  match BOOLEAN,
  differences TEXT
) AS $$
DECLARE
  v_diffs TEXT;
BEGIN
  -- Simple JSON comparison (can be extended for complex scenarios)
  v_diffs := '';

  IF p_expected ->> 'email_sent' IS NOT NULL
    AND (p_expected ->> 'email_sent')::BOOLEAN != (p_actual ->> 'email_sent')::BOOLEAN THEN
    v_diffs := v_diffs || 'email_sent mismatch; ';
  END IF;

  IF p_expected ->> 'task_created' IS NOT NULL
    AND (p_expected ->> 'task_created')::BOOLEAN != (p_actual ->> 'task_created')::BOOLEAN THEN
    v_diffs := v_diffs || 'task_created mismatch; ';
  END IF;

  RETURN QUERY SELECT
    (v_diffs = '')::BOOLEAN,
    NULLIF(v_diffs, '');
END;
$$ LANGUAGE plpgsql IMMUTABLE;

-- Function to validate test before saving
CREATE OR REPLACE FUNCTION automation.validate_test_before_save()
RETURNS TRIGGER AS $$
BEGIN
  -- Validate test data exists
  IF NEW.test_data_json = '{}' OR NEW.test_data_json IS NULL THEN
    RAISE EXCEPTION 'Test data is required';
  END IF;

  -- Validate expected outcome exists
  IF NEW.expected_outcome_json = '{}' OR NEW.expected_outcome_json IS NULL THEN
    RAISE EXCEPTION 'Expected outcome is required';
  END IF;

  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trigger_validate_test_before_save
  BEFORE INSERT OR UPDATE ON automation.automation_tests
  FOR EACH ROW
  EXECUTE FUNCTION automation.validate_test_before_save();

-- Function to record test execution
CREATE OR REPLACE FUNCTION automation.record_test_execution(
  p_test_id BIGINT,
  p_actual_outcome JSONB,
  p_simulated_actions JSONB,
  p_error_msg TEXT DEFAULT NULL
)
RETURNS BOOLEAN AS $$
DECLARE
  v_test automation.automation_tests%ROWTYPE;
  v_match BOOLEAN;
  v_differences TEXT;
BEGIN
  SELECT * INTO v_test FROM automation.automation_tests WHERE id = p_test_id;

  IF v_test IS NULL THEN
    RAISE EXCEPTION 'Test not found';
  END IF;

  -- Compare outcomes
  SELECT match INTO v_match
  FROM automation.compare_test_outcomes(v_test.expected_outcome_json, p_actual_outcome);

  -- Update test record
  UPDATE automation.automation_tests
  SET
    actual_outcome_json = p_actual_outcome,
    simulated_actions_json = p_simulated_actions,
    passed = v_match,
    result_status = CASE
      WHEN p_error_msg IS NOT NULL THEN 'failed'::automation.test_result_status
      WHEN v_match THEN 'passed'::automation.test_result_status
      ELSE 'inconclusive'::automation.test_result_status
    END,
    error_message = p_error_msg,
    execution_start_at = COALESCE(execution_start_at, now()),
    execution_end_at = now(),
    execution_duration_ms = EXTRACT(EPOCH FROM (now() - COALESCE(execution_start_at, now())))::INT * 1000,
    updated_at = now()
  WHERE id = p_test_id;

  RETURN v_match;
END;
$$ LANGUAGE plpgsql;

-- Comment on table
COMMENT ON TABLE automation.automation_tests IS 'Safe testing of workflows with synthetic data before production activation. Tests trigger conditions, actions, and error handling.';
COMMENT ON COLUMN automation.automation_tests.test_data_json IS 'Synthetic data to run workflow against: {trigger_data, context fields, ...}';
COMMENT ON COLUMN automation.automation_tests.simulated_actions_json IS 'Actions that would be executed, without actually executing them: [{type, status: would_execute, details}, ...]';
