-- Gap register: "Audit collaboration" (Audit Management, MEDIUM priority, category 42).
-- Migration 6404.
--
-- Checked live before writing anything here (read-only execute_sql against tgnlwebvbuppafytztym):
--   - compliance.audit_engagements / compliance.audit_engagement_steps (migration 6270) exist and
--     are wired live via backend/services/accounting-service/audit-sampling.js. A step has only a
--     free-text "notes" column (single value, overwritten by whoever edits it last) and an
--     engagement has no discussion surface at all.
--   - compliance.evidence_attachments (migration 6395) is the polymorphic subject_type/subject_id
--     pattern this codebase already uses for "attach something to an audit engagement or one of its
--     steps" (file references). There is no equivalent for a threaded remark -- grepped the whole
--     backend for "attestation", "comment" and "collaborat" and found nothing that lets more than
--     one person leave a dated, attributed note on an audit engagement or step; "notes" is
--     single-value and has no author or timestamp per entry.
--   - public.tenant_members.role is confirmed live to hold exactly four values: owner, admin,
--     accountant, viewer. This migration's RLS never references any other role.
--
-- What this adds: compliance.audit_comments, one append-only row per remark, polymorphic over the
-- same two subject types evidence_attachments already recognises (audit_engagement,
-- audit_engagement_step), so one engagement's running discussion and a single step's discussion
-- both live in the same table. Comments are never edited after posting (immutable, same spirit as
-- an audit trail) -- only a fresh comment or a delete by its own author or an owner/admin for
-- moderation. No file storage, no @mention notification engine: this is plain threaded text, not
-- an AI feature, matching the gap register's "collaboration tools" ask at its narrowest, buildable
-- scope.
--
-- NOT APPLIED. Live database apply needs the founder's yes.

CREATE TABLE IF NOT EXISTS compliance.audit_comments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  subject_type TEXT NOT NULL CHECK (subject_type IN ('audit_engagement', 'audit_engagement_step')),
  subject_id UUID NOT NULL,
  body TEXT NOT NULL CHECK (length(btrim(body)) BETWEEN 1 AND 4000),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS audit_comments_subject_idx
  ON compliance.audit_comments (tenant_id, subject_type, subject_id, created_at);

-- Owners, admins and accountants can discuss an engagement or step (the same roles that can edit
-- one, per audit_engagement_steps' own write policy); viewers can read the discussion but not post.
-- A comment can be deleted by its own author, or by an owner/admin for moderation -- never updated.
ALTER TABLE compliance.audit_comments ENABLE ROW LEVEL SECURITY;

CREATE POLICY audit_comments_view ON compliance.audit_comments FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));

CREATE POLICY audit_comments_insert ON compliance.audit_comments FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));

CREATE POLICY audit_comments_delete ON compliance.audit_comments FOR DELETE
  USING (
    created_by = auth.uid()
    OR tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin'))
  );

GRANT SELECT, INSERT, DELETE ON compliance.audit_comments TO authenticated;
