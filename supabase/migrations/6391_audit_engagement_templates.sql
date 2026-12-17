-- Audit engagement templates
-- Migration 6391: compliance.audit_engagement_templates — a tenant's own reusable checklist for a
-- recurring audit type (e.g. "Q4 inventory count" or "Annual SOX walkthrough"), so a new engagement
-- does not have to start from a blank checklist every time or be limited to the five built-in
-- templates hard-coded in audit-sampling-calc.js (AUDIT_TEMPLATES: revenue, purchases, cash, payroll,
-- journals). Those built-in templates are unchanged and still selectable by template_key; this table
-- adds tenant-owned templates selectable by template_id. compliance.audit_engagements gets a
-- template_id column pointing at the template an engagement was created from, if any.
-- Engagements, steps and samples themselves are migration 6270 (audit-sampling.js); not repeated here.
-- NOT APPLIED. Live database apply needs the founder's yes.

CREATE TABLE IF NOT EXISTS compliance.audit_engagement_templates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 200),
  description TEXT,
  -- Each entry: { "title": "...", "area": "...", "test_type": "attribute" | "monetary" | null }
  steps JSONB NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(steps) = 'array'),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, name)
);

CREATE INDEX IF NOT EXISTS audit_engagement_templates_tenant_idx ON compliance.audit_engagement_templates (tenant_id, name);

ALTER TABLE compliance.audit_engagements ADD COLUMN IF NOT EXISTS template_id UUID
  REFERENCES compliance.audit_engagement_templates(id) ON DELETE SET NULL;
CREATE INDEX IF NOT EXISTS audit_engagements_template_idx ON compliance.audit_engagements (template_id) WHERE template_id IS NOT NULL;

-- Owners, admins and accountants manage templates; viewers can read them (same shape as 6270).
ALTER TABLE compliance.audit_engagement_templates ENABLE ROW LEVEL SECURITY;
CREATE POLICY audit_engagement_templates_view ON compliance.audit_engagement_templates FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));
CREATE POLICY audit_engagement_templates_insert ON compliance.audit_engagement_templates FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY audit_engagement_templates_update ON compliance.audit_engagement_templates FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY audit_engagement_templates_delete ON compliance.audit_engagement_templates FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));

GRANT SELECT, INSERT, UPDATE, DELETE ON compliance.audit_engagement_templates TO authenticated;
