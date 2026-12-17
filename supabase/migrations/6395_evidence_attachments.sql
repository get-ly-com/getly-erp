-- GRC gap register: "Evidence management" (Audit Management + SOX Compliance, MEDIUM/HIGH priority).
-- migration 6395.
--
-- Context (read before touching this file): compliance.audit_engagement_steps (migration 6270) and
-- compliance.sox_controls / sox_control_samples (migration 6180) both describe a check that needs
-- proof, but neither has a place to keep an attached file. An audit engagement step has only a
-- free-text notes column. A SOX control sample has evidence_ref, a free-text label such as
-- "pay-run-2026-10-07.pdf", with no room for more than one document per sample, and no description
-- or uploader. grc.vendor_evidence (schema read live) is the established evidence-storage convention
-- in this codebase: it stores a path/name/metadata reference, not file bytes, keyed by a single FK
-- (profile_id) to one parent table. There is no existing polymorphic subject_type/subject_id
-- attachment table anywhere in this codebase -- checked for entity_type, attachable_type and
-- record_type/record_id columns across every migration; none exist.
--
-- This migration adds exactly that: a generic evidence-attachment table following the
-- vendor_evidence path/name/metadata convention, keyed polymorphically so ONE table can attach a
-- supporting document reference to either an audit_engagement_step or a sox_control_samples row (a
-- control test result), instead of bolting a separate evidence table onto each. No file-upload
-- mechanism is added here -- this stores a path and a description, same as vendor_evidence already
-- does; getting bytes into that path is out of scope.
-- NOT APPLIED. Live database apply needs the founder's yes.
--
-- Coordination note: a parallel wave-9 agent (build/g9-audit-exec) is working on audit-sampling
-- templates in this same compliance schema in a separate worktree/branch at the same time. This
-- migration only adds a new table (compliance.evidence_attachments) and touches no existing table --
-- not audit_engagements, audit_engagement_steps, audit_samples, audit_sample_items, sox_controls or
-- sox_control_samples. Migration number 6395 was chosen to leave 6391-6394 free for that agent.

CREATE TABLE IF NOT EXISTS compliance.evidence_attachments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  subject_type TEXT NOT NULL CHECK (subject_type IN ('audit_engagement_step', 'sox_control_sample')),
  subject_id UUID NOT NULL,
  file_path TEXT NOT NULL CHECK (length(btrim(file_path)) BETWEEN 1 AND 1000),
  file_name TEXT NOT NULL CHECK (length(btrim(file_name)) BETWEEN 1 AND 300),
  description TEXT CHECK (description IS NULL OR length(description) <= 2000),
  uploaded_by UUID REFERENCES auth.users(id) ON DELETE SET NULL DEFAULT auth.uid(),
  uploaded_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS evidence_attachments_subject_idx
  ON compliance.evidence_attachments (tenant_id, subject_type, subject_id);

-- Owners, admins and accountants attach and remove evidence; viewers can read it.
ALTER TABLE compliance.evidence_attachments ENABLE ROW LEVEL SECURITY;
CREATE POLICY evidence_attachments_view ON compliance.evidence_attachments FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));
CREATE POLICY evidence_attachments_insert ON compliance.evidence_attachments FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY evidence_attachments_update ON compliance.evidence_attachments FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY evidence_attachments_delete ON compliance.evidence_attachments FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));

GRANT SELECT, INSERT, UPDATE, DELETE ON compliance.evidence_attachments TO authenticated;
