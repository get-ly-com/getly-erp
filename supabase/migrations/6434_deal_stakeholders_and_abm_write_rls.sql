-- Gap register category 25: "Influence mapping" (HIGH) and "Account-based marketing" (MEDIUM).
-- Wave 14, build/g14-influence-abm.
--
-- Findings checked live before writing anything here (read-only execute_sql against
-- tgnlwebvbuppafytztym; no DDL run):
--   - crm.abm_lists and crm.abm_list_accounts already exist live: a named list (name, goal)
--     and its curated accounts (company_id, tier in tier_1/tier_2/tier_3) -- exactly the
--     "target a campaign at a curated, named list of accounts" shape this gap register item
--     asks for. But rowsecurity is enabled on both with only a SELECT policy each
--     (abm_lists_read, abm_accounts_read keyed off tenant_members membership) -- no INSERT,
--     UPDATE, DELETE or ALL policy anywhere, and no migration file in this repo's history
--     created either table (they were applied directly, outside this repo's migration trail).
--     With RLS enabled and no write policy, every write through the app-level anon-key
--     connection is denied by default; only a service-role connection bypassing RLS could ever
--     have written to them, and `grep -ril abm backend/services` found zero backend code
--     referencing either table. Nobody could create or edit an account list through the app.
--   - crm.account_plan_stakeholders also already exists live (plan_id, contact_id, role in
--     decision_maker/influencer/champion/blocker/user, attitude in supporter/neutral/detractor,
--     strength 1-5), but it is scoped to crm.account_plans (an account-level relationship plan,
--     keyed on company_id), not to a deal/opportunity. The gap register item explicitly wants
--     per-deal stakeholder mapping ("for a deal/opportunity, map out the stakeholders ...");
--     crm.deals has no link to crm.account_plans, so the existing table cannot answer that
--     question. It is left exactly as is; this migration adds a new, deal-scoped table instead,
--     deliberately mirroring the existing role vocabulary for consistency but using a single
--     1-5 support_level field (the gap register's own wording: "a plain 1-5 or similar scale
--     the rep sets themselves") rather than the existing table's separate attitude+strength.
--   - public.tenant_members.role is confirmed live to hold exactly four values: owner, admin,
--     accountant, viewer. This migration never references any other role.
--   - marketing.campaigns already has live write RLS (tenant_writes, ALL, role <> 'viewer',
--     from migration 6420) and existing CRUD in backend/services/crm-service/marketing.js.
--     Nothing like an account-level targeting concept existed on it before this migration.
--
-- What this migration adds:
--   1. crm.deal_stakeholders (new) -- one row per (deal, contact): role, support_level (1-5,
--      the rep's own judgement, no AI-inferred score), optional notes. RLS mirrors the
--      tenant_rows/tenant_writes pair already used on crm.deals/crm.companies/crm.contacts:
--      any tenant member may read, any member who is not a 'viewer' may write.
--   2. tenant_writes (ALL, role <> 'viewer') on crm.abm_lists and crm.abm_list_accounts,
--      mirroring the shape already used on marketing.campaigns/journeys (migration 6420). The
--      existing abm_lists_read / abm_accounts_read SELECT policies are untouched.
--   3. marketing.campaigns.abm_list_id (nullable, FK to crm.abm_lists) -- "target this named
--      list of accounts" becomes one field on the campaign, instead of new join-table
--      machinery. Writable immediately: campaigns already has write RLS (point above).
--
-- NOT APPLIED. Live database apply needs the founder's yes.

-- 1. Influence mapping: per-deal stakeholder roles and support level, set by the rep.
CREATE TABLE IF NOT EXISTS crm.deal_stakeholders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  deal_id uuid NOT NULL REFERENCES crm.deals(id) ON DELETE CASCADE,
  contact_id uuid NOT NULL REFERENCES crm.contacts(id) ON DELETE CASCADE,
  role text NOT NULL DEFAULT 'influencer'
    CHECK (role IN ('decision_maker', 'influencer', 'champion', 'blocker', 'user')),
  support_level integer NOT NULL DEFAULT 3 CHECK (support_level BETWEEN 1 AND 5),
  notes text CHECK (notes IS NULL OR length(notes) <= 2000),
  created_by uuid DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (deal_id, contact_id)
);

CREATE INDEX IF NOT EXISTS deal_stakeholders_deal_idx ON crm.deal_stakeholders (deal_id);
CREATE INDEX IF NOT EXISTS deal_stakeholders_contact_idx ON crm.deal_stakeholders (contact_id);

ALTER TABLE crm.deal_stakeholders ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS tenant_rows ON crm.deal_stakeholders;
CREATE POLICY tenant_rows ON crm.deal_stakeholders
  FOR SELECT
  USING (
    tenant_id IN (SELECT tenant_members.tenant_id FROM tenant_members WHERE tenant_members.user_id = auth.uid())
  );

DROP POLICY IF EXISTS tenant_writes ON crm.deal_stakeholders;
CREATE POLICY tenant_writes ON crm.deal_stakeholders
  FOR ALL
  USING (
    tenant_id IN (
      SELECT tenant_members.tenant_id FROM tenant_members
      WHERE tenant_members.user_id = auth.uid() AND tenant_members.role <> 'viewer'
    )
  )
  WITH CHECK (
    tenant_id IN (
      SELECT tenant_members.tenant_id FROM tenant_members
      WHERE tenant_members.user_id = auth.uid() AND tenant_members.role <> 'viewer'
    )
  );

-- 2. Account-based marketing: the write policies crm.abm_lists / crm.abm_list_accounts never got.
DROP POLICY IF EXISTS tenant_writes ON crm.abm_lists;
CREATE POLICY tenant_writes ON crm.abm_lists
  FOR ALL
  USING (
    tenant_id IN (
      SELECT tenant_members.tenant_id FROM tenant_members
      WHERE tenant_members.user_id = auth.uid() AND tenant_members.role <> 'viewer'
    )
  )
  WITH CHECK (
    tenant_id IN (
      SELECT tenant_members.tenant_id FROM tenant_members
      WHERE tenant_members.user_id = auth.uid() AND tenant_members.role <> 'viewer'
    )
  );

DROP POLICY IF EXISTS tenant_writes ON crm.abm_list_accounts;
CREATE POLICY tenant_writes ON crm.abm_list_accounts
  FOR ALL
  USING (
    tenant_id IN (
      SELECT tenant_members.tenant_id FROM tenant_members
      WHERE tenant_members.user_id = auth.uid() AND tenant_members.role <> 'viewer'
    )
  )
  WITH CHECK (
    tenant_id IN (
      SELECT tenant_members.tenant_id FROM tenant_members
      WHERE tenant_members.user_id = auth.uid() AND tenant_members.role <> 'viewer'
    )
  );

-- 3. "Target this named list of accounts": one nullable link from a campaign to an ABM list.
ALTER TABLE marketing.campaigns
  ADD COLUMN IF NOT EXISTS abm_list_id uuid REFERENCES crm.abm_lists(id) ON DELETE SET NULL;

CREATE INDEX IF NOT EXISTS campaigns_abm_list_idx ON marketing.campaigns (abm_list_id) WHERE abm_list_id IS NOT NULL;
