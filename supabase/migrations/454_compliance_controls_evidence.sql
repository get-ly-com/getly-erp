-- Compliance control tests with evidence tracking
-- Migration 454: Create compliance.tests and compliance.test_evidence tables
-- Track control ownership, test results, and evidence files for audit compliance
-- Applied: 2026-11-23

CREATE SCHEMA IF NOT EXISTS compliance;
GRANT USAGE ON SCHEMA compliance TO authenticated;

-- Compliance test categories and controls
CREATE TABLE IF NOT EXISTS compliance.tests (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  code TEXT NOT NULL,
  name TEXT NOT NULL,
  description TEXT,
  category TEXT NOT NULL,
  jurisdiction TEXT,
  owner_user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  owner_name TEXT,
  status TEXT CHECK (status IN ('active', 'inactive', 'paused')) DEFAULT 'active',
  frequency TEXT CHECK (frequency IN ('weekly', 'monthly', 'quarterly', 'annually')) DEFAULT 'monthly',
  next_due_date DATE,
  last_test_date DATE,
  last_result TEXT CHECK (last_result IN ('pass', 'fail', 'partial', 'pending')) DEFAULT 'pending',
  notes TEXT,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(tenant_id, code)
);

-- Evidence files and test results
CREATE TABLE IF NOT EXISTS compliance.test_evidence (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  test_id UUID NOT NULL REFERENCES compliance.tests(id) ON DELETE CASCADE,
  test_date DATE NOT NULL,
  result TEXT NOT NULL CHECK (result IN ('pass', 'fail', 'partial')),
  evidence_url TEXT,
  file_name TEXT,
  file_size INT,
  file_type TEXT,
  findings TEXT,
  remediation_notes TEXT,
  verified_by_user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  verified_by_name TEXT,
  verified_at TIMESTAMP,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- Compliance audit log for all test executions
CREATE TABLE IF NOT EXISTS compliance.audit_log (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  test_id UUID NOT NULL REFERENCES compliance.tests(id) ON DELETE CASCADE,
  event_type TEXT NOT NULL,
  event_date TIMESTAMP NOT NULL DEFAULT NOW(),
  user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  user_name TEXT,
  details JSONB,
  created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

-- RLS Policies for compliance tests
ALTER TABLE compliance.tests ENABLE ROW LEVEL SECURITY;
CREATE POLICY compliance_tests_view ON compliance.tests FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'auditor')));
CREATE POLICY compliance_tests_insert ON compliance.tests FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'auditor')));
CREATE POLICY compliance_tests_update ON compliance.tests FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'auditor')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'auditor')));
CREATE POLICY compliance_tests_delete ON compliance.tests FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

-- RLS Policies for test evidence
ALTER TABLE compliance.test_evidence ENABLE ROW LEVEL SECURITY;
CREATE POLICY compliance_evidence_view ON compliance.test_evidence FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'auditor')));
CREATE POLICY compliance_evidence_insert ON compliance.test_evidence FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'auditor')));
CREATE POLICY compliance_evidence_update ON compliance.test_evidence FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'auditor')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'auditor')));
CREATE POLICY compliance_evidence_delete ON compliance.test_evidence FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

-- RLS Policies for audit log
ALTER TABLE compliance.audit_log ENABLE ROW LEVEL SECURITY;
CREATE POLICY compliance_audit_view ON compliance.audit_log FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'auditor')));
CREATE POLICY compliance_audit_insert ON compliance.audit_log FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'auditor')));

-- Function to get all compliance tests with their latest evidence
CREATE OR REPLACE FUNCTION compliance.get_tests(p_tenant UUID DEFAULT NULL)
  RETURNS TABLE(
    id UUID,
    code TEXT,
    name TEXT,
    description TEXT,
    category TEXT,
    jurisdiction TEXT,
    owner_name TEXT,
    status TEXT,
    frequency TEXT,
    next_due_date DATE,
    last_test_date DATE,
    last_result TEXT,
    notes TEXT,
    evidence_count INT
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_tenant UUID;
BEGIN
  IF p_tenant IS NULL THEN
    SELECT current_setting('request.jwt.claims')::jsonb->>'sub'::uuid INTO v_tenant;
  ELSE
    v_tenant := p_tenant;
  END IF;

  RETURN QUERY
  SELECT
    t.id,
    t.code,
    t.name,
    t.description,
    t.category,
    t.jurisdiction,
    t.owner_name,
    t.status,
    t.frequency,
    t.next_due_date,
    t.last_test_date,
    t.last_result,
    t.notes,
    COUNT(e.id)::INT
  FROM compliance.tests t
  LEFT JOIN compliance.test_evidence e ON e.test_id = t.id
  WHERE t.tenant_id = v_tenant
  GROUP BY t.id
  ORDER BY t.code;
END;
$function$;

-- Function to run a compliance test and log the result
CREATE OR REPLACE FUNCTION compliance.run_test(
  p_tenant UUID,
  p_test_id UUID,
  p_result TEXT,
  p_findings TEXT DEFAULT NULL,
  p_evidence_url TEXT DEFAULT NULL,
  p_file_name TEXT DEFAULT NULL
)
  RETURNS TABLE(
    id UUID,
    test_id UUID,
    test_date DATE,
    result TEXT,
    findings TEXT,
    verified_at TIMESTAMP
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_evidence_id UUID;
  v_test compliance.tests;
BEGIN
  -- Verify test exists and belongs to tenant
  SELECT * INTO v_test FROM compliance.tests
    WHERE id = p_test_id AND tenant_id = p_tenant;

  IF v_test.id IS NULL THEN
    RAISE EXCEPTION 'Test not found';
  END IF;

  -- Insert evidence record
  INSERT INTO compliance.test_evidence (
    tenant_id, test_id, test_date, result, findings, evidence_url, file_name, verified_by_user_id, verified_by_name, verified_at
  ) VALUES (
    p_tenant, p_test_id, CURRENT_DATE, p_result, p_findings, p_evidence_url, p_file_name,
    auth.uid(), (SELECT email FROM auth.users WHERE id = auth.uid()), NOW()
  )
  RETURNING test_evidence.id INTO v_evidence_id;

  -- Update test with latest result
  UPDATE compliance.tests
  SET
    last_test_date = CURRENT_DATE,
    last_result = p_result,
    next_due_date = CASE
      WHEN frequency = 'weekly' THEN CURRENT_DATE + INTERVAL '7 days'
      WHEN frequency = 'monthly' THEN CURRENT_DATE + INTERVAL '1 month'
      WHEN frequency = 'quarterly' THEN CURRENT_DATE + INTERVAL '3 months'
      WHEN frequency = 'annually' THEN CURRENT_DATE + INTERVAL '1 year'
      ELSE next_due_date
    END,
    updated_at = NOW()
  WHERE id = p_test_id;

  -- Log the test execution
  INSERT INTO compliance.audit_log (
    tenant_id, test_id, event_type, user_id, user_name, details
  ) VALUES (
    p_tenant, p_test_id, 'test_executed', auth.uid(),
    (SELECT email FROM auth.users WHERE id = auth.uid()),
    jsonb_build_object('result', p_result, 'evidence_id', v_evidence_id)
  );

  RETURN QUERY
  SELECT
    ce.id,
    ce.test_id,
    ce.test_date,
    ce.result,
    ce.findings,
    ce.verified_at
  FROM compliance.test_evidence ce
  WHERE ce.id = v_evidence_id;
END;
$function$;

-- Function to log compliance evidence
CREATE OR REPLACE FUNCTION compliance.log_evidence(
  p_tenant UUID,
  p_test_id UUID,
  p_evidence_data JSONB
)
  RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
  UPDATE compliance.test_evidence
  SET
    findings = COALESCE(p_evidence_data->>'findings', findings),
    remediation_notes = COALESCE(p_evidence_data->>'remediation_notes', remediation_notes),
    file_size = COALESCE((p_evidence_data->>'file_size')::INT, file_size),
    file_type = COALESCE(p_evidence_data->>'file_type', file_type),
    updated_at = NOW()
  WHERE tenant_id = p_tenant AND test_id = p_test_id
    AND test_date = CURRENT_DATE
  ORDER BY created_at DESC
  LIMIT 1;

  RETURN FOUND;
END;
$function$;

-- Function to get compliance status overview
CREATE OR REPLACE FUNCTION compliance.get_status(p_tenant UUID DEFAULT NULL)
  RETURNS TABLE(
    total_tests INT,
    passing INT,
    failing INT,
    pending INT,
    due_this_month INT,
    overdue INT,
    compliance_score NUMERIC
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_tenant UUID;
  v_total INT;
  v_passing INT;
  v_failing INT;
  v_pending INT;
  v_due INT;
  v_overdue INT;
BEGIN
  IF p_tenant IS NULL THEN
    SELECT current_setting('request.jwt.claims')::jsonb->>'sub'::uuid INTO v_tenant;
  ELSE
    v_tenant := p_tenant;
  END IF;

  SELECT COUNT(*) INTO v_total FROM compliance.tests WHERE tenant_id = v_tenant AND status = 'active';
  SELECT COUNT(*) INTO v_passing FROM compliance.tests WHERE tenant_id = v_tenant AND status = 'active' AND last_result = 'pass';
  SELECT COUNT(*) INTO v_failing FROM compliance.tests WHERE tenant_id = v_tenant AND status = 'active' AND last_result = 'fail';
  SELECT COUNT(*) INTO v_pending FROM compliance.tests WHERE tenant_id = v_tenant AND status = 'active' AND last_result IN ('pending', 'partial');
  SELECT COUNT(*) INTO v_due FROM compliance.tests WHERE tenant_id = v_tenant AND status = 'active'
    AND next_due_date BETWEEN CURRENT_DATE AND CURRENT_DATE + INTERVAL '30 days';
  SELECT COUNT(*) INTO v_overdue FROM compliance.tests WHERE tenant_id = v_tenant AND status = 'active'
    AND next_due_date < CURRENT_DATE;

  RETURN QUERY SELECT
    v_total,
    COALESCE(v_passing, 0),
    COALESCE(v_failing, 0),
    COALESCE(v_pending, 0),
    COALESCE(v_due, 0),
    COALESCE(v_overdue, 0),
    CASE WHEN v_total > 0 THEN round(100.0 * v_passing / v_total, 1)::NUMERIC ELSE 0 END;
END;
$function$;

-- Indexes for better query performance
CREATE INDEX idx_compliance_tests_tenant ON compliance.tests(tenant_id);
CREATE INDEX idx_compliance_tests_status ON compliance.tests(status);
CREATE INDEX idx_compliance_tests_category ON compliance.tests(category);
CREATE INDEX idx_compliance_evidence_test ON compliance.test_evidence(test_id);
CREATE INDEX idx_compliance_evidence_date ON compliance.test_evidence(test_date);
CREATE INDEX idx_compliance_audit_tenant ON compliance.audit_log(tenant_id);
CREATE INDEX idx_compliance_audit_date ON compliance.audit_log(event_date);

GRANT SELECT, INSERT, UPDATE, DELETE ON compliance.tests TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON compliance.test_evidence TO authenticated;
GRANT SELECT, INSERT ON compliance.audit_log TO authenticated;
GRANT EXECUTE ON FUNCTION compliance.get_tests TO authenticated;
GRANT EXECUTE ON FUNCTION compliance.run_test TO authenticated;
GRANT EXECUTE ON FUNCTION compliance.log_evidence TO authenticated;
GRANT EXECUTE ON FUNCTION compliance.get_status TO authenticated;
