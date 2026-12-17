-- Collaborative S&OP (Sales & Operations Planning)
-- Migration 6373: inventory.sop_cycles (one row per tenant per month) and inventory.sop_proposals
-- (one row per proposal a stakeholder makes for that month; the log, not just the latest).
-- This is a workflow on top of the existing statistical forecast (inventory.demand_forecast_runs /
-- demand_forecast_results, migration 6230): a cycle can point at the run it started from, and each
-- side (demand planning, supply/operations, finance) proposes a number for the period with a note,
-- converging to one consensus number that one person records as agreed.
-- Chosen as 6373 because the branch's own sequence, as of this migration, stops at 6367
-- (6367_diversity_report_source.sql); nothing in this file touches inventory.demand_forecast_runs,
-- demand_forecast_results or the procure.df_* tables (df_scenarios, df_settings, df_snapshots,
-- df_sop_reviews) -- those already exist and are untouched here. df_sop_reviews is a single
-- demand/supply/finance note per month with no per-stakeholder numbers and no proposal history;
-- this migration adds that, it does not replace or migrate df_sop_reviews.
-- NOT APPLIED. Live database apply needs the founder's yes.

CREATE SCHEMA IF NOT EXISTS inventory;
GRANT USAGE ON SCHEMA inventory TO authenticated;

CREATE TABLE IF NOT EXISTS inventory.sop_cycles (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  period_month DATE NOT NULL,
  forecast_run_id UUID REFERENCES inventory.demand_forecast_runs(id) ON DELETE SET NULL,
  item_id UUID REFERENCES inventory.items(id) ON DELETE SET NULL,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'in_review', 'agreed')),
  consensus_qty NUMERIC CHECK (consensus_qty IS NULL OR consensus_qty >= 0),
  consensus_note TEXT CHECK (consensus_note IS NULL OR char_length(consensus_note) <= 1000),
  agreed_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  agreed_at TIMESTAMPTZ,
  created_by UUID DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  -- An item-scoped cycle and the all-items cycle for the same month can both exist; two cycles for
  -- the exact same (tenant, month, item-or-none) cannot.
  UNIQUE (tenant_id, period_month, item_id)
);

CREATE TABLE IF NOT EXISTS inventory.sop_proposals (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  cycle_id UUID NOT NULL REFERENCES inventory.sop_cycles(id) ON DELETE CASCADE,
  role TEXT NOT NULL CHECK (role IN ('demand_planner', 'supply_planner', 'finance')),
  proposed_qty NUMERIC NOT NULL CHECK (proposed_qty >= 0),
  note TEXT CHECK (note IS NULL OR char_length(note) <= 1000),
  created_by UUID DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS inventory_sop_cycles_tenant_idx
  ON inventory.sop_cycles (tenant_id, period_month DESC);
CREATE INDEX IF NOT EXISTS inventory_sop_proposals_cycle_idx
  ON inventory.sop_proposals (tenant_id, cycle_id, created_at ASC);

ALTER TABLE inventory.sop_cycles ENABLE ROW LEVEL SECURITY;
CREATE POLICY inventory_sop_cycles_view ON inventory.sop_cycles FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));
CREATE POLICY inventory_sop_cycles_insert ON inventory.sop_cycles FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY inventory_sop_cycles_update ON inventory.sop_cycles FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY inventory_sop_cycles_delete ON inventory.sop_cycles FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));

ALTER TABLE inventory.sop_proposals ENABLE ROW LEVEL SECURITY;
CREATE POLICY inventory_sop_proposals_view ON inventory.sop_proposals FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));
CREATE POLICY inventory_sop_proposals_insert ON inventory.sop_proposals FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY inventory_sop_proposals_delete ON inventory.sop_proposals FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));

GRANT SELECT, INSERT, UPDATE, DELETE ON inventory.sop_cycles TO authenticated;
GRANT SELECT, INSERT, DELETE ON inventory.sop_proposals TO authenticated;

-- Moves a cycle to 'agreed' and stamps who agreed it (auth.uid(), not a value the client can set).
-- Refuses unless demand planning, supply/operations and finance have each proposed a number at least
-- once (role has only 3 possible values, so 3 distinct roles means all 3 are in), and unless the
-- caller is an owner, admin or accountant for the tenant -- the same roles the RLS policies allow to
-- write these tables, checked again here because this function runs as its owner, not the caller.
CREATE OR REPLACE FUNCTION inventory.agree_sop_cycle(p_tenant UUID, p_cycle UUID, p_qty NUMERIC, p_note TEXT)
RETURNS inventory.sop_cycles
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $$
DECLARE
  v_cycle inventory.sop_cycles;
  v_roles INTEGER;
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.tenant_members WHERE user_id = auth.uid() AND tenant_id = p_tenant AND role IN ('owner', 'admin', 'accountant')
  ) THEN
    RAISE EXCEPTION 'Only owners, admins or accountants can agree an S&OP plan' USING ERRCODE = '42501';
  END IF;

  IF p_qty IS NULL OR p_qty < 0 THEN
    RAISE EXCEPTION 'Consensus quantity must be zero or more';
  END IF;

  SELECT * INTO v_cycle FROM inventory.sop_cycles WHERE id = p_cycle AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'S&OP cycle not found';
  END IF;
  IF v_cycle.status = 'agreed' THEN
    RAISE EXCEPTION 'This cycle already has an agreed plan';
  END IF;

  SELECT count(DISTINCT role) INTO v_roles FROM inventory.sop_proposals WHERE cycle_id = p_cycle AND tenant_id = p_tenant;
  IF v_roles < 3 THEN
    RAISE EXCEPTION 'Demand planning, supply and finance must each propose a number first';
  END IF;

  UPDATE inventory.sop_cycles
  SET status = 'agreed', consensus_qty = p_qty, consensus_note = p_note,
      agreed_by = auth.uid(), agreed_at = now(), updated_at = now()
  WHERE id = p_cycle AND tenant_id = p_tenant
  RETURNING * INTO v_cycle;

  RETURN v_cycle;
END;
$$;

REVOKE ALL ON FUNCTION inventory.agree_sop_cycle(UUID, UUID, NUMERIC, TEXT) FROM public, anon;
GRANT EXECUTE ON FUNCTION inventory.agree_sop_cycle(UUID, UUID, NUMERIC, TEXT) TO authenticated;

NOTIFY pgrst, 'reload schema';
