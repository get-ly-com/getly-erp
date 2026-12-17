-- Cost centre hierarchy and cost allocation (step-down, by percent or by driver)
-- Migration 6260. Reuses accounting.cost_centers (supabase-migration-009) and adds a parent link to it.
-- New: accounting.cost_alloc_rules, accounting.cost_alloc_runs, accounting.cost_alloc_run_lines.
-- NOT APPLIED. Live database apply needs the founder's yes.

-- 1. Hierarchy on the existing cost centres table
ALTER TABLE accounting.cost_centers ADD COLUMN IF NOT EXISTS parent_id UUID;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'cost_centers_parent_fkey') THEN
    -- Same-tenant parent only: (tenant_id, parent_id) must match (tenant_id, id) (unique key from migration 048)
    ALTER TABLE accounting.cost_centers ADD CONSTRAINT cost_centers_parent_fkey
      FOREIGN KEY (tenant_id, parent_id) REFERENCES accounting.cost_centers (tenant_id, id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'cost_centers_not_own_parent') THEN
    ALTER TABLE accounting.cost_centers ADD CONSTRAINT cost_centers_not_own_parent CHECK (parent_id IS NULL OR parent_id <> id);
  END IF;
END;
$$;

CREATE INDEX IF NOT EXISTS idx_cost_centers_parent ON accounting.cost_centers (tenant_id, parent_id);

-- Rejects a parent that is the centre itself or one of its descendants
CREATE OR REPLACE FUNCTION accounting.cost_centers_no_cycle()
RETURNS TRIGGER
LANGUAGE plpgsql SET search_path = ''
AS $$
BEGIN
  IF NEW.parent_id IS NULL THEN RETURN NEW; END IF;
  IF EXISTS (
    WITH RECURSIVE up AS (
      SELECT c.id, c.parent_id, 1 AS depth FROM accounting.cost_centers c
        WHERE c.id = NEW.parent_id AND c.tenant_id = NEW.tenant_id
      UNION ALL
      SELECT c.id, c.parent_id, up.depth + 1 FROM accounting.cost_centers c
        JOIN up ON c.id = up.parent_id
        WHERE c.tenant_id = NEW.tenant_id AND up.depth < 1000
    )
    SELECT 1 FROM up WHERE up.id = NEW.id
  ) THEN
    RAISE EXCEPTION 'A cost centre cannot sit under itself or one of its own children';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS cost_centers_no_cycle ON accounting.cost_centers;
CREATE TRIGGER cost_centers_no_cycle BEFORE INSERT OR UPDATE OF parent_id ON accounting.cost_centers
  FOR EACH ROW EXECUTE FUNCTION accounting.cost_centers_no_cycle();

-- Existing column grants (migration 009) cover code, name, is_active; add parent_id
GRANT INSERT (parent_id) ON accounting.cost_centers TO authenticated;
GRANT UPDATE (parent_id) ON accounting.cost_centers TO authenticated;

-- 2. Allocation rules. Targets are a JSON array so a rule and its split are saved in one write:
--    percent: [{"cost_center_id": "...", "percent": 40}, ...]   (must add up to 100, checked by the API)
--    driver:  [{"cost_center_id": "...", "driver_value": 12}, ...] (headcount, m2, revenue, ...)
CREATE TABLE IF NOT EXISTS accounting.cost_alloc_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(trim(name)) > 0),
  source_cost_center_id UUID NOT NULL,
  method TEXT NOT NULL CHECK (method IN ('percent', 'driver')),
  driver_name TEXT,
  sequence INT NOT NULL DEFAULT 1 CHECK (sequence > 0),
  targets JSONB NOT NULL CHECK (jsonb_typeof(targets) = 'array' AND jsonb_array_length(targets) > 0),
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, name),
  CHECK (method <> 'driver' OR length(trim(coalesce(driver_name, ''))) > 0),
  FOREIGN KEY (tenant_id, source_cost_center_id) REFERENCES accounting.cost_centers (tenant_id, id)
);

-- One active rule per source centre
CREATE UNIQUE INDEX IF NOT EXISTS cost_alloc_rules_one_active_source
  ON accounting.cost_alloc_rules (tenant_id, source_cost_center_id) WHERE is_active;
CREATE INDEX IF NOT EXISTS idx_cost_alloc_rules_tenant ON accounting.cost_alloc_rules (tenant_id, sequence);

-- 3. Saved allocation runs and their lines (the full from -> to table)
CREATE TABLE IF NOT EXISTS accounting.cost_alloc_runs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  period_start DATE NOT NULL,
  period_end DATE NOT NULL,
  total_cost NUMERIC(14,2) NOT NULL,
  result JSONB NOT NULL,
  notes TEXT,
  created_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (period_end >= period_start)
);
CREATE INDEX IF NOT EXISTS idx_cost_alloc_runs_tenant ON accounting.cost_alloc_runs (tenant_id, period_start DESC);

CREATE TABLE IF NOT EXISTS accounting.cost_alloc_run_lines (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  run_id UUID NOT NULL REFERENCES accounting.cost_alloc_runs(id) ON DELETE CASCADE,
  step_order INT NOT NULL CHECK (step_order > 0),
  rule_id UUID REFERENCES accounting.cost_alloc_rules(id) ON DELETE SET NULL,
  source_cost_center_id UUID NOT NULL,
  target_cost_center_id UUID NOT NULL,
  amount NUMERIC(14,2) NOT NULL,
  FOREIGN KEY (tenant_id, source_cost_center_id) REFERENCES accounting.cost_centers (tenant_id, id),
  FOREIGN KEY (tenant_id, target_cost_center_id) REFERENCES accounting.cost_centers (tenant_id, id)
);
CREATE INDEX IF NOT EXISTS idx_cost_alloc_run_lines_run ON accounting.cost_alloc_run_lines (run_id, step_order);
CREATE INDEX IF NOT EXISTS idx_cost_alloc_run_lines_rule ON accounting.cost_alloc_run_lines (rule_id);

-- 4. Row level security (roles from public.tenant_members: owner, admin, accountant, viewer)
ALTER TABLE accounting.cost_alloc_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.cost_alloc_runs ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.cost_alloc_run_lines ENABLE ROW LEVEL SECURITY;

DO $$
DECLARE
  target TEXT;
BEGIN
  FOREACH target IN ARRAY ARRAY['cost_alloc_rules', 'cost_alloc_runs', 'cost_alloc_run_lines'] LOOP
    EXECUTE format('DROP POLICY IF EXISTS %I ON accounting.%I', target || '_view', target);
    EXECUTE format(
      'CREATE POLICY %I ON accounting.%I FOR SELECT TO authenticated
         USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members
           WHERE user_id = (select auth.uid()) AND role IN (''owner'', ''admin'', ''accountant'', ''viewer'')))',
      target || '_view', target);
    EXECUTE format('DROP POLICY IF EXISTS %I ON accounting.%I', target || '_insert', target);
    EXECUTE format(
      'CREATE POLICY %I ON accounting.%I FOR INSERT TO authenticated
         WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members
           WHERE user_id = (select auth.uid()) AND role IN (''owner'', ''admin'', ''accountant'')))',
      target || '_insert', target);
    EXECUTE format('DROP POLICY IF EXISTS %I ON accounting.%I', target || '_delete', target);
    EXECUTE format(
      'CREATE POLICY %I ON accounting.%I FOR DELETE TO authenticated
         USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members
           WHERE user_id = (select auth.uid()) AND role IN (''owner'', ''admin'', ''accountant'')))',
      target || '_delete', target);
  END LOOP;
END;
$$;

-- Rules can be edited; saved runs are a record and are never edited, only deleted
DROP POLICY IF EXISTS cost_alloc_rules_update ON accounting.cost_alloc_rules;
CREATE POLICY cost_alloc_rules_update ON accounting.cost_alloc_rules FOR UPDATE TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members
    WHERE user_id = (select auth.uid()) AND role IN ('owner', 'admin', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members
    WHERE user_id = (select auth.uid()) AND role IN ('owner', 'admin', 'accountant')));

GRANT SELECT, INSERT, UPDATE, DELETE ON accounting.cost_alloc_rules TO authenticated;
GRANT SELECT, INSERT, DELETE ON accounting.cost_alloc_runs TO authenticated;
GRANT SELECT, INSERT, DELETE ON accounting.cost_alloc_run_lines TO authenticated;
