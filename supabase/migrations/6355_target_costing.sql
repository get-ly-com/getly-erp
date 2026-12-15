-- 6355: Target costing.
-- Given a target selling price and a target margin %, backs into the maximum allowable cost for a
-- product, then compares that target cost with the item's actual cost today to show the gap to close.
--
-- Actual cost is never recomputed here: it is read at save time from whichever source already owns
-- it -- mfg.bom_cost() for an item with an active bill of materials (mfg.boms, migration mfg module),
-- otherwise inventory.items.avg_cost. This table only stores the snapshot used for each save, so a
-- past target-cost record still reads correctly after the underlying cost later changes.
-- The maths (back into cost, work out the gap) lives in backend/services/accounting-service/target-costing-calc.js.
-- NOT APPLIED. Live database apply needs the founder's yes.

CREATE TABLE IF NOT EXISTS accounting.target_costs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  item_id UUID NOT NULL,
  target_price NUMERIC(14,4) NOT NULL CHECK (target_price > 0),
  target_margin_pct NUMERIC(6,2) NOT NULL CHECK (target_margin_pct >= 0 AND target_margin_pct <= 100),
  target_cost NUMERIC(14,4) NOT NULL CHECK (target_cost >= 0),
  actual_cost NUMERIC(14,4) NOT NULL CHECK (actual_cost >= 0),
  cost_source TEXT NOT NULL CHECK (cost_source IN ('stock', 'bom')),
  cost_gap NUMERIC(14,4) NOT NULL,
  cost_gap_pct NUMERIC(10,2),
  gap_status TEXT NOT NULL CHECK (gap_status IN ('over_target', 'under_target', 'on_target')),
  notes TEXT,
  created_by UUID DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, item_id),
  FOREIGN KEY (tenant_id, item_id) REFERENCES inventory.items (tenant_id, id) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_target_costs_tenant ON accounting.target_costs (tenant_id, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_target_costs_gap_status ON accounting.target_costs (tenant_id, gap_status);

-- Row level security (roles from public.tenant_members: owner, admin, accountant, viewer)
ALTER TABLE accounting.target_costs ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS target_costs_view ON accounting.target_costs;
CREATE POLICY target_costs_view ON accounting.target_costs FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members
    WHERE user_id = (select auth.uid()) AND role IN ('owner', 'admin', 'accountant', 'viewer')));

DROP POLICY IF EXISTS target_costs_insert ON accounting.target_costs;
CREATE POLICY target_costs_insert ON accounting.target_costs FOR INSERT TO authenticated
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members
    WHERE user_id = (select auth.uid()) AND role IN ('owner', 'admin', 'accountant')));

DROP POLICY IF EXISTS target_costs_update ON accounting.target_costs;
CREATE POLICY target_costs_update ON accounting.target_costs FOR UPDATE TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members
    WHERE user_id = (select auth.uid()) AND role IN ('owner', 'admin', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members
    WHERE user_id = (select auth.uid()) AND role IN ('owner', 'admin', 'accountant')));

DROP POLICY IF EXISTS target_costs_delete ON accounting.target_costs;
CREATE POLICY target_costs_delete ON accounting.target_costs FOR DELETE TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members
    WHERE user_id = (select auth.uid()) AND role IN ('owner', 'admin', 'accountant')));

GRANT SELECT, INSERT, UPDATE, DELETE ON accounting.target_costs TO authenticated;
