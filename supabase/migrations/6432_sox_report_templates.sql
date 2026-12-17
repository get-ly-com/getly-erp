-- SOX reporting templates
-- Migration 6432: compliance.sox_report_templates — a tenant's own reusable template for the recurring
-- SOX reporting package a company must produce (e.g. "Q3 Management Certification"), structured as a
-- list of sections, each selecting which controls to include by process and/or control type. So a new
-- reporting period does not start from a blank page every quarter.
--
-- Same table shape and RLS shape as compliance.audit_engagement_templates (migration 6391): a tenant's
-- own reusable structure, owner/admin/accountant manage, viewer reads. Applied here to a different
-- report domain — a SOX report/certification package, not an audit engagement checklist — and kept
-- deliberately separate from that table and from any generic cross-framework "compliance reporting
-- templates" table another wave-14 gap item may add: SOX reporting has its own regulatory shape
-- (quarterly/annual management certification, control testing summary, deficiency log) distinct from a
-- generic compliance framework report.
--
-- Report generation itself is read-only: it draws on the already-live compliance.sox_controls and
-- compliance.sox_test_runs (migration 6393) and is not stored — see sox-report-templates.js.
-- NOT APPLIED. Live database apply needs the founder's yes.

CREATE TABLE IF NOT EXISTS compliance.sox_report_templates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 200),
  description TEXT,
  report_type TEXT NOT NULL CHECK (report_type IN (
    'quarterly_certification', 'annual_certification', 'control_testing_summary', 'deficiency_log'
  )),
  -- Each entry: { "title": "...", "process": "..." | null, "control_type": "preventive" | "detective" | null }.
  -- A control is included in a section when it matches every non-null filter the section sets.
  sections JSONB NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(sections) = 'array'),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, name)
);

CREATE INDEX IF NOT EXISTS sox_report_templates_tenant_idx ON compliance.sox_report_templates (tenant_id, name);

-- Owners, admins and accountants manage templates; viewers can read them (same shape as 6391 / 6270).
ALTER TABLE compliance.sox_report_templates ENABLE ROW LEVEL SECURITY;
CREATE POLICY sox_report_templates_view ON compliance.sox_report_templates FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));
CREATE POLICY sox_report_templates_insert ON compliance.sox_report_templates FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY sox_report_templates_update ON compliance.sox_report_templates FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY sox_report_templates_delete ON compliance.sox_report_templates FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));

GRANT SELECT, INSERT, UPDATE, DELETE ON compliance.sox_report_templates TO authenticated;
