-- Wave 14, build/g14-guided-selling. Guided selling (crm.guide_questions/guide_rules + their
-- CRUD/scoring functions) is already live and unwired -- see guided-selling.js for the backend
-- wiring. The one real gap this migration closes: crm.product_rules has row-level security
-- ENABLED but, as found live, zero policies at all, so no anon/authenticated client can ever
-- read it (not even its own tenant's rows) -- the column list below is read-only and mirrors the
-- existing read policies on the sibling tables this feature already depends on
-- (guide_questions_read, guide_rules_read: same tenant-membership check, SELECT only).
--
-- Without this, /guided-selling/walk could not validate a recommendation against
-- requires/excludes/min_qty/max_qty/bundle_with at all -- it would always see an empty rule set.
--
-- Idempotent: safe to run again (DROP POLICY IF EXISTS before CREATE).
--
-- NOT APPLIED. Live database apply needs the founder's yes.

drop policy if exists product_rules_read on crm.product_rules;

create policy product_rules_read on crm.product_rules
  for select
  to authenticated
  using (
    tenant_id in (select m.tenant_id from public.tenant_members m where m.user_id = auth.uid())
  );
