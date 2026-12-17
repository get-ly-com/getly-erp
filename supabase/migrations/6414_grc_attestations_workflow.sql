-- Gap register: three duplicate lines closed by one build --
--   category 41 "Compliance certification tracking" (MEDIUM)
--   category 44 "Compliance certification" (SOX, MEDIUM)
--   the compliance-attestation half of what sits next to access-certification (migration 6400,
--   wave 10) -- that migration certifies one tenant_members row's access; this one is for
--   attesting to a written statement generally ("our Q3 SOX controls were operating
--   effectively", "this vendor's data handling meets our policy"), not access specifically.
-- Wave 12, build/g12-attestations.
--
-- Checked live before writing anything here (read-only execute_sql against tgnlwebvbuppafytztym;
-- no DDL run):
--   - grc.attestations and grc.attestation_responses already exist live, with RLS enabled, but
--     only a read policy on each (attestations_member_read, attestation_responses_read). No
--     write policy exists on either table and no backend route anywhere referenced them --
--     confirmed by grepping the whole backend for "attestation" before writing this file.
--   - grc.attestations columns: id, tenant_id, title, statement, period (text, default ''),
--     due_on (date, nullable), control_id (uuid, nullable, FK -> grc.controls(id) ON DELETE SET
--     NULL), created_at, created_by (uuid, default auth.uid()). There is NO assignee/owner
--     column -- a request is tenant-wide, not addressed to one member.
--   - grc.attestation_responses columns: id, tenant_id, attestation_id (FK ->
--     grc.attestations(id) ON DELETE CASCADE), user_id (FK -> auth.users(id)), answer (text,
--     CHECK IN ('pending','confirmed','exception'), default 'pending'), comment (text, CHECK
--     length <= 2000, default ''), answered_at (nullable). UNIQUE (attestation_id, user_id): one
--     response per member per request, upsertable.
--   - Because attestations has no assignee column, "who must respond" is never a fixed list --
--     any tenant member who can read the request may answer it for themselves. That makes
--     attestation_responses.user_id the opposite of compliance.access_certifications' shape: here
--     the responder attests for themselves (self-attestation is the whole point), so there is no
--     not-self-certify rule to mirror from access-certification.
--   - public.tenant_members.role is confirmed live to hold exactly four values: owner, admin,
--     accountant, viewer. This migration's RLS never references any other role.
--   - grc.requirements / grc.requirement_controls / grc.controls (used live by
--     compliance-gap.js, wave 9) are the framework/control model attestations.control_id can
--     optionally point into; this migration adds no new requirement/control machinery, it only
--     lets an attestation reference an existing control.
--
-- What this adds:
--   - Write policies for grc.attestations (INSERT: owner/admin/accountant) and
--     grc.attestation_responses (INSERT/UPDATE: the caller's own row only, also restricted to
--     owner/admin/accountant -- a viewer may read a request but, like every other write surface
--     in this schema, may not act on it). No DELETE policy on either table: an attestation
--     request and its responses are a record, not something to retract, the same append-only
--     spirit compliance.audit_comments and compliance.access_certifications already follow here.
--   - No new overdue-sweep function or cron job: unlike compliance.sox_control_overdue (migration
--     6393), there is no assignee list to notify, so a notification sweep would have nobody to
--     notify yet. Overdue detection is instead a plain due_on < CURRENT_DATE filter, computed in
--     the route layer (./backend/services/accounting-service/attestations.js) directly off the
--     existing due_on column -- the thinnest addition the live columns actually support, not an
--     invented cadence concept.
--
-- NOT APPLIED. Live database apply needs the founder's yes.

DROP POLICY IF EXISTS attestations_insert ON grc.attestations;
CREATE POLICY attestations_insert ON grc.attestations
  FOR INSERT TO authenticated
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.tenant_members m
       WHERE m.tenant_id = attestations.tenant_id
         AND m.user_id = auth.uid()
         AND m.role IN ('owner', 'admin', 'accountant')
    )
  );

DROP POLICY IF EXISTS attestation_responses_insert ON grc.attestation_responses;
CREATE POLICY attestation_responses_insert ON grc.attestation_responses
  FOR INSERT TO authenticated
  WITH CHECK (
    user_id = auth.uid()
    AND EXISTS (
      SELECT 1 FROM public.tenant_members m
       WHERE m.tenant_id = attestation_responses.tenant_id
         AND m.user_id = auth.uid()
         AND m.role IN ('owner', 'admin', 'accountant')
    )
  );

-- A caller amends only their own response (re-submitting / changing confirmed <-> exception,
-- editing their note). The same role and self-only restriction as the insert policy.
DROP POLICY IF EXISTS attestation_responses_update ON grc.attestation_responses;
CREATE POLICY attestation_responses_update ON grc.attestation_responses
  FOR UPDATE TO authenticated
  USING (
    user_id = auth.uid()
    AND EXISTS (
      SELECT 1 FROM public.tenant_members m
       WHERE m.tenant_id = attestation_responses.tenant_id
         AND m.user_id = auth.uid()
         AND m.role IN ('owner', 'admin', 'accountant')
    )
  )
  WITH CHECK (
    user_id = auth.uid()
    AND EXISTS (
      SELECT 1 FROM public.tenant_members m
       WHERE m.tenant_id = attestation_responses.tenant_id
         AND m.user_id = auth.uid()
         AND m.role IN ('owner', 'admin', 'accountant')
    )
  );

GRANT INSERT ON grc.attestations TO authenticated;
GRANT INSERT, UPDATE ON grc.attestation_responses TO authenticated;
