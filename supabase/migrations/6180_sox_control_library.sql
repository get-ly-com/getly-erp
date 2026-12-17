-- SOX control library and control testing
-- Migration 6180: sox controls (owner, frequency, evidence requirement), per-sample evidence and stored test runs.
-- Reuses the compliance schema from migration 454 (same tenant scoping and RLS roles). A control can link to
-- an existing compliance.tests row. Sample-level evidence needs its own table because compliance.test_evidence
-- holds one row per test per day. The pass/fail rules are in backend/services/accounting-service/sox-control-calc.js.
-- Not applied to any database.

CREATE SCHEMA IF NOT EXISTS compliance;
GRANT USAGE ON SCHEMA compliance TO authenticated;

-- Control library: one row per key control for a company
CREATE TABLE IF NOT EXISTS compliance.sox_controls (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  code TEXT NOT NULL,
  name TEXT NOT NULL,
  process TEXT,
  objective TEXT,
  control_type TEXT NOT NULL DEFAULT 'detective' CHECK (control_type IN ('preventive', 'detective')),
  frequency TEXT NOT NULL CHECK (frequency IN ('daily', 'weekly', 'monthly', 'quarterly', 'annually', 'per_event')),
  owner_role TEXT,
  owner_name TEXT,
  owner_user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  evidence_requirement TEXT NOT NULL,
  requires_approval BOOLEAN NOT NULL DEFAULT TRUE,
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'inactive')),
  compliance_test_id UUID REFERENCES compliance.tests(id) ON DELETE SET NULL,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(tenant_id, code)
);

-- Samples drawn for a control: evidence reference, evidence date, preparer and approver
CREATE TABLE IF NOT EXISTS compliance.sox_control_samples (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  control_id UUID NOT NULL REFERENCES compliance.sox_controls(id) ON DELETE CASCADE,
  sample_ref TEXT NOT NULL,
  evidence_ref TEXT,
  evidence_date DATE,
  preparer TEXT,
  approver TEXT,
  created_at TIMESTAMP NOT NULL DEFAULT NOW(),
  UNIQUE(control_id, sample_ref)
);

-- Stored results of each control test run (append-only)
CREATE TABLE IF NOT EXISTS compliance.sox_test_runs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  control_id UUID NOT NULL REFERENCES compliance.sox_controls(id) ON DELETE CASCADE,
  period_start DATE NOT NULL,
  period_end DATE NOT NULL,
  result TEXT NOT NULL CHECK (result IN ('pass', 'fail')),
  sample_size INT NOT NULL DEFAULT 0,
  exception_count INT NOT NULL DEFAULT 0,
  exceptions JSONB NOT NULL DEFAULT '[]'::jsonb,
  control_reasons JSONB NOT NULL DEFAULT '[]'::jsonb,
  tested_by_user_id UUID DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  tested_at TIMESTAMP NOT NULL DEFAULT NOW(),
  CHECK (period_end >= period_start)
);

-- RLS: same roles as compliance.tests in migration 454
ALTER TABLE compliance.sox_controls ENABLE ROW LEVEL SECURITY;
CREATE POLICY sox_controls_view ON compliance.sox_controls FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'auditor')));
CREATE POLICY sox_controls_insert ON compliance.sox_controls FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));
CREATE POLICY sox_controls_update ON compliance.sox_controls FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));
CREATE POLICY sox_controls_delete ON compliance.sox_controls FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner')));

ALTER TABLE compliance.sox_control_samples ENABLE ROW LEVEL SECURITY;
CREATE POLICY sox_samples_view ON compliance.sox_control_samples FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'auditor')));
CREATE POLICY sox_samples_insert ON compliance.sox_control_samples FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));
CREATE POLICY sox_samples_update ON compliance.sox_control_samples FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));
CREATE POLICY sox_samples_delete ON compliance.sox_control_samples FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner')));

ALTER TABLE compliance.sox_test_runs ENABLE ROW LEVEL SECURITY;
CREATE POLICY sox_runs_view ON compliance.sox_test_runs FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'auditor')));
CREATE POLICY sox_runs_insert ON compliance.sox_test_runs FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'auditor')));

CREATE INDEX idx_sox_controls_tenant ON compliance.sox_controls(tenant_id);
CREATE INDEX idx_sox_samples_control ON compliance.sox_control_samples(control_id);
CREATE INDEX idx_sox_runs_control ON compliance.sox_test_runs(control_id, tested_at);

GRANT SELECT, INSERT, UPDATE, DELETE ON compliance.sox_controls TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON compliance.sox_control_samples TO authenticated;
GRANT SELECT, INSERT ON compliance.sox_test_runs TO authenticated;
