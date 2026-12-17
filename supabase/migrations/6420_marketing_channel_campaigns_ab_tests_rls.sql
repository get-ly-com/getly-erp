-- Wave 12: wiring marketing.ab_tests (A/B testing) and the four channel-campaign tables
-- (mms_campaigns, sms_campaigns, push_campaigns, wa_campaigns) into real backend routes for the
-- first time. All five tables already existed live with RLS enabled, but their write-side policy
-- coverage was incomplete or entirely missing -- found by reading pg_policies before writing any
-- route:
--   - marketing.ab_tests, sms_campaigns, wa_campaigns: only a SELECT policy existed
--     ("access_view", gated through access.readable_tenants('marketing.view')). No INSERT/
--     UPDATE/DELETE policy at all, so writes were impossible for any role, including owner.
--   - marketing.mms_campaigns, push_campaigns: ZERO policies of any kind, despite RLS being
--     enabled. Every operation, including SELECT, was denied to every non-service-role caller.
--     Exposing new routes on these two without adding both a read and a write policy here would
--     have been a new gap, not a fix for the one this wave closes.
--
-- This migration adds, for all five tables, a write policy restricted to this project's standing
-- role convention (public.tenant_members.role: owner, admin, accountant, viewer -- viewer is
-- read-only everywhere else, so it is excluded from writes here too), and a read policy for the
-- two tables that had none. Additive only: no column, no data change.
--
-- mms_campaigns and push_campaigns use a column named "tenant", not "tenant_id" like every other
-- table here -- read from information_schema.columns, not assumed.
--
-- NOT APPLIED. Live database apply needs the founder's yes.

-- ---------- marketing.ab_tests ----------
DROP POLICY IF EXISTS ab_tests_write ON marketing.ab_tests;
CREATE POLICY ab_tests_write ON marketing.ab_tests FOR ALL TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));

-- ---------- marketing.sms_campaigns ----------
DROP POLICY IF EXISTS sms_campaigns_write ON marketing.sms_campaigns;
CREATE POLICY sms_campaigns_write ON marketing.sms_campaigns FOR ALL TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));

-- ---------- marketing.wa_campaigns ----------
DROP POLICY IF EXISTS wa_campaigns_write ON marketing.wa_campaigns;
CREATE POLICY wa_campaigns_write ON marketing.wa_campaigns FOR ALL TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));

-- ---------- marketing.mms_campaigns (had no policy of any kind) ----------
DROP POLICY IF EXISTS mms_campaigns_view ON marketing.mms_campaigns;
CREATE POLICY mms_campaigns_view ON marketing.mms_campaigns FOR SELECT TO authenticated
  USING (tenant IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));

DROP POLICY IF EXISTS mms_campaigns_write ON marketing.mms_campaigns;
CREATE POLICY mms_campaigns_write ON marketing.mms_campaigns FOR ALL TO authenticated
  USING (tenant IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')))
  WITH CHECK (tenant IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));

-- ---------- marketing.push_campaigns (had no policy of any kind) ----------
DROP POLICY IF EXISTS push_campaigns_view ON marketing.push_campaigns;
CREATE POLICY push_campaigns_view ON marketing.push_campaigns FOR SELECT TO authenticated
  USING (tenant IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));

DROP POLICY IF EXISTS push_campaigns_write ON marketing.push_campaigns;
CREATE POLICY push_campaigns_write ON marketing.push_campaigns FOR ALL TO authenticated
  USING (tenant IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')))
  WITH CHECK (tenant IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
