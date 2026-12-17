-- Compliance report templates
-- Migration 6432: compliance.report_templates -- a tenant's own reusable layout for presenting
-- compliance status (e.g. "Quarterly Board Compliance Report" -- which framework, which
-- requirement/control groups, and a note on what evidence to include), so a new report does not
-- start from a blank page every time. Mirrors compliance.audit_engagement_templates' shape
-- (migration 6391) -- same tenant-owned-reusable-template pattern -- applied to a different
-- report domain: this backs compliance reports (Compliance Tracking gap register, "Compliance
-- reporting templates"), not audit checklists.
-- Companion gap item "Compliance analytics" needs no new table: it is a read-only rollup route
-- (compliance-analytics.js) over grc.requirements / grc.requirement_controls / grc.controls /
-- grc.control_tests / grc.control_evidence / grc.frameworks, which already exist and are already
-- RLS-guarded.
-- NOT APPLIED. Live database apply needs the founder's yes.

CREATE TABLE IF NOT EXISTS compliance.report_templates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 200),
  description TEXT,
  -- Each entry: { "title": "...", "framework_id": uuid|null, "requirement_ids": [uuid, ...],
  -- "control_ids": [uuid, ...], "note": "..." }. Ids are recorded references into
  -- grc.frameworks / grc.requirements / grc.controls by id only (no FK): a template describes
  -- what a report should include, and keeps describing it even if the referenced framework,
  -- requirement or control is later renamed or removed.
  sections JSONB NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(sections) = 'array'),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, name)
);

CREATE INDEX IF NOT EXISTS report_templates_tenant_idx ON compliance.report_templates (tenant_id, name);

-- Owners, admins and accountants manage templates; viewers can read them (same shape as 6391).
ALTER TABLE compliance.report_templates ENABLE ROW LEVEL SECURITY;
CREATE POLICY report_templates_view ON compliance.report_templates FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));
CREATE POLICY report_templates_insert ON compliance.report_templates FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY report_templates_update ON compliance.report_templates FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY report_templates_delete ON compliance.report_templates FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));

GRANT SELECT, INSERT, UPDATE, DELETE ON compliance.report_templates TO authenticated;
