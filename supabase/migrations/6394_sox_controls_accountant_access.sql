-- Fix: compliance.sox_controls / sox_control_samples / sox_test_runs (migration 6180) grant SELECT
-- (and, for the first two, UPDATE/DELETE) only to owner, admin and viewer -- 'accountant' was left
-- out of every one of these policies, unlike every other table added since (dunning_steps,
-- cost_alloc_rules, target_costs and so on all include accountant for read, and usually for write
-- too). This was found while checking a wave-9 agent's claim that these policies referenced dead
-- 'manager'/'auditor' roles -- they do not; the live policies are exactly owner/admin/viewer, which
-- is the real, narrower bug this migration fixes.
-- Additive, no data change: widens four existing SELECT policies and two existing UPDATE policies to
-- also allow accountant, matching the role set used everywhere else in this project
-- (public.tenant_members: owner, admin, accountant, viewer). Does not touch the owner-only DELETE
-- policies or the INSERT policies (which already have no USING clause restricting by role, so
-- nothing there needs widening). NOT APPLIED. Live database apply needs the founder's yes.

DROP POLICY IF EXISTS sox_controls_view ON compliance.sox_controls;
CREATE POLICY sox_controls_view ON compliance.sox_controls FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));

DROP POLICY IF EXISTS sox_controls_update ON compliance.sox_controls;
CREATE POLICY sox_controls_update ON compliance.sox_controls FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));

DROP POLICY IF EXISTS sox_samples_view ON compliance.sox_control_samples;
CREATE POLICY sox_samples_view ON compliance.sox_control_samples FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));

DROP POLICY IF EXISTS sox_samples_update ON compliance.sox_control_samples;
CREATE POLICY sox_samples_update ON compliance.sox_control_samples FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));

DROP POLICY IF EXISTS sox_runs_view ON compliance.sox_test_runs;
CREATE POLICY sox_runs_view ON compliance.sox_test_runs FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));
