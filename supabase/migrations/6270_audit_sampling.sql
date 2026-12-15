-- Audit engagements, checklists and audit samples
-- Migration 6270: compliance.audit_engagements (one audit job), compliance.audit_engagement_steps
-- (its checklist; a step can point at a SOX key control), compliance.audit_samples (a drawn sample:
-- method, seed and set-up, so it can be drawn again the same way) and compliance.audit_sample_items
-- (each picked record, its test result and any exception).
-- Sampling and evaluation are plain rules in the accounting service (audit-sampling-calc.js). No AI.
-- Reads accounting.journal_entries, journal_lines, invoices, bills and payments; does not change them.
-- SOX control testing samples stay in compliance.sox_control_samples (migration 6180); not repeated here.
-- NOT APPLIED. Live database apply needs the founder's yes.

CREATE TABLE IF NOT EXISTS compliance.audit_engagements (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 200),
  template_key TEXT,
  scope TEXT,
  period_start DATE,
  period_end DATE,
  status TEXT NOT NULL DEFAULT 'planning' CHECK (status IN ('planning', 'fieldwork', 'review', 'closed')),
  materiality NUMERIC(14,2) CHECK (materiality >= 0),
  tolerable_misstatement NUMERIC(14,2) CHECK (tolerable_misstatement >= 0),
  conclusion TEXT,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (period_end IS NULL OR period_start IS NULL OR period_end >= period_start)
);

CREATE TABLE IF NOT EXISTS compliance.audit_engagement_steps (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  engagement_id UUID NOT NULL REFERENCES compliance.audit_engagements(id) ON DELETE CASCADE,
  position INT NOT NULL DEFAULT 0,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 300),
  area TEXT,
  test_type TEXT CHECK (test_type IN ('attribute', 'monetary')),
  sox_control_id UUID REFERENCES compliance.sox_controls(id) ON DELETE SET NULL,
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'in_progress', 'done', 'not_applicable')),
  notes TEXT,
  done_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS compliance.audit_samples (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  engagement_id UUID NOT NULL REFERENCES compliance.audit_engagements(id) ON DELETE CASCADE,
  step_id UUID REFERENCES compliance.audit_engagement_steps(id) ON DELETE SET NULL,
  name TEXT,
  source TEXT NOT NULL CHECK (source IN ('manual', 'journal_entries', 'invoices', 'bills', 'payments')),
  source_from DATE,
  source_to DATE,
  method TEXT NOT NULL CHECK (method IN ('random', 'systematic', 'mus', 'stratified')),
  test_type TEXT NOT NULL CHECK (test_type IN ('attribute', 'monetary')),
  seed TEXT NOT NULL,
  settings JSONB NOT NULL DEFAULT '{}'::jsonb,
  confidence NUMERIC(5,4) NOT NULL CHECK (confidence > 0 AND confidence < 1),
  tolerable_rate NUMERIC(6,5) CHECK (tolerable_rate > 0 AND tolerable_rate < 1),
  expected_rate NUMERIC(6,5) CHECK (expected_rate >= 0 AND expected_rate < 1),
  tolerable_misstatement NUMERIC(14,2) CHECK (tolerable_misstatement > 0),
  sampling_interval NUMERIC(16,4),
  population_count INT NOT NULL DEFAULT 0 CHECK (population_count >= 0),
  population_value NUMERIC(16,2) NOT NULL DEFAULT 0,
  sample_count INT NOT NULL DEFAULT 0 CHECK (sample_count >= 0),
  sample_value NUMERIC(16,2) NOT NULL DEFAULT 0,
  strata JSONB NOT NULL DEFAULT '[]'::jsonb,
  status TEXT NOT NULL DEFAULT 'testing' CHECK (status IN ('testing', 'evaluated')),
  result TEXT CHECK (result IN ('pass', 'fail')),
  evaluation JSONB,
  evaluated_at TIMESTAMPTZ,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (source_to IS NULL OR source_from IS NULL OR source_to >= source_from),
  CHECK (test_type <> 'attribute' OR tolerable_rate IS NOT NULL),
  CHECK (test_type <> 'monetary' OR tolerable_misstatement IS NOT NULL)
);

CREATE TABLE IF NOT EXISTS compliance.audit_sample_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  sample_id UUID NOT NULL REFERENCES compliance.audit_samples(id) ON DELETE CASCADE,
  item_ref TEXT NOT NULL,
  label TEXT,
  item_date DATE,
  book_value NUMERIC(16,2) NOT NULL,
  stratum TEXT,
  hits INT NOT NULL DEFAULT 1 CHECK (hits >= 1),
  top_stratum BOOLEAN NOT NULL DEFAULT false,
  tested BOOLEAN NOT NULL DEFAULT false,
  is_exception BOOLEAN NOT NULL DEFAULT false,
  audited_value NUMERIC(16,2),
  exception_note TEXT,
  tested_at TIMESTAMPTZ,
  UNIQUE (sample_id, item_ref)
);

CREATE INDEX IF NOT EXISTS audit_engagements_tenant_idx ON compliance.audit_engagements (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS audit_engagement_steps_engagement_idx ON compliance.audit_engagement_steps (tenant_id, engagement_id, position);
CREATE INDEX IF NOT EXISTS audit_engagement_steps_sox_idx ON compliance.audit_engagement_steps (sox_control_id) WHERE sox_control_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS audit_samples_engagement_idx ON compliance.audit_samples (tenant_id, engagement_id, created_at DESC);
CREATE INDEX IF NOT EXISTS audit_samples_step_idx ON compliance.audit_samples (step_id) WHERE step_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS audit_sample_items_sample_idx ON compliance.audit_sample_items (tenant_id, sample_id);

-- Owners, admins and accountants run audits; viewers can read them.
ALTER TABLE compliance.audit_engagements ENABLE ROW LEVEL SECURITY;
CREATE POLICY audit_engagements_view ON compliance.audit_engagements FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));
CREATE POLICY audit_engagements_insert ON compliance.audit_engagements FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY audit_engagements_update ON compliance.audit_engagements FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY audit_engagements_delete ON compliance.audit_engagements FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));

ALTER TABLE compliance.audit_engagement_steps ENABLE ROW LEVEL SECURITY;
CREATE POLICY audit_engagement_steps_view ON compliance.audit_engagement_steps FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));
CREATE POLICY audit_engagement_steps_insert ON compliance.audit_engagement_steps FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY audit_engagement_steps_update ON compliance.audit_engagement_steps FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY audit_engagement_steps_delete ON compliance.audit_engagement_steps FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));

ALTER TABLE compliance.audit_samples ENABLE ROW LEVEL SECURITY;
CREATE POLICY audit_samples_view ON compliance.audit_samples FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));
CREATE POLICY audit_samples_insert ON compliance.audit_samples FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY audit_samples_update ON compliance.audit_samples FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY audit_samples_delete ON compliance.audit_samples FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));

ALTER TABLE compliance.audit_sample_items ENABLE ROW LEVEL SECURITY;
CREATE POLICY audit_sample_items_view ON compliance.audit_sample_items FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));
CREATE POLICY audit_sample_items_insert ON compliance.audit_sample_items FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY audit_sample_items_update ON compliance.audit_sample_items FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY audit_sample_items_delete ON compliance.audit_sample_items FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));

GRANT SELECT, INSERT, UPDATE, DELETE ON compliance.audit_engagements TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON compliance.audit_engagement_steps TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON compliance.audit_samples TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON compliance.audit_sample_items TO authenticated;
