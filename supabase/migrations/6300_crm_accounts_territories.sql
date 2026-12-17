-- Account hierarchy for the CRM (migration 6300). Purely additive to the LIVE shape.
-- NOT APPLIED. Live database apply needs the founder's yes.
--
-- Checked against the live database on 2026-12-15 (read-only):
--   * crm.territories, crm.territory_rules, crm.territory_reps, crm.territory_targets already exist, with the
--     routing functions crm.save_territory, delete_territory, territory_match, territory_owner, route_facts,
--     rerun_territory_routing, test_territory_routing, territories_overview, territory_performance and the
--     triggers crm.prepare_lead (leads) and b_route_company (companies). This migration does NOT touch any of them.
--     Rules stay in crm.territory_rules (no rules jsonb / priority columns: the live matcher ranks by rule specificity).
--   * crm.companies already has country, region, postcode, employees, territory_id (FK companies_territory_id_fkey).
--   * crm.leads already has industry, country, region, postcode, employees, territory_id (FK leads_territory_id_fkey).
--   * Missing, and added here: crm.companies.parent_id, the (tenant_id, id) key it needs, the parent FK,
--     the not-own-parent check, the no-loop trigger and an index.
--   * crm.companies already has table-wide grants for authenticated and a tenant_writes policy (not viewer),
--     which cover the new column. No grant or policy changes.

-- 1. Same-tenant key on companies so parent_id can point at (tenant_id, id). Absent live.
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid = 'crm.companies'::regclass AND contype IN ('u', 'p')
      AND conkey = ARRAY[
        (SELECT attnum FROM pg_attribute WHERE attrelid = 'crm.companies'::regclass AND attname = 'tenant_id'),
        (SELECT attnum FROM pg_attribute WHERE attrelid = 'crm.companies'::regclass AND attname = 'id')]::int2[]
  ) THEN
    ALTER TABLE crm.companies ADD CONSTRAINT companies_tenant_id_id_key UNIQUE (tenant_id, id);
  END IF;
END;
$$;

-- 2. Parent account column (absent live)
ALTER TABLE crm.companies ADD COLUMN IF NOT EXISTS parent_id UUID;

DO $$
BEGIN
  -- Same-tenant parent only. Deleting a parent detaches its children (only parent_id is cleared; Postgres 15+, live is 17).
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'companies_parent_fkey' AND conrelid = 'crm.companies'::regclass) THEN
    ALTER TABLE crm.companies ADD CONSTRAINT companies_parent_fkey
      FOREIGN KEY (tenant_id, parent_id) REFERENCES crm.companies (tenant_id, id) ON DELETE SET NULL (parent_id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'companies_not_own_parent' AND conrelid = 'crm.companies'::regclass) THEN
    ALTER TABLE crm.companies ADD CONSTRAINT companies_not_own_parent CHECK (parent_id IS NULL OR parent_id <> id);
  END IF;
END;
$$;

CREATE INDEX IF NOT EXISTS idx_crm_companies_parent ON crm.companies (tenant_id, parent_id) WHERE parent_id IS NOT NULL;

-- 3. Rejects a parent that is the account itself or one of its descendants.
-- SECURITY DEFINER so the walk sees every account in the company, even ones row-level access hides from the caller.
CREATE OR REPLACE FUNCTION crm.companies_no_cycle()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NEW.parent_id IS NULL THEN RETURN NEW; END IF;
  IF EXISTS (
    WITH RECURSIVE up AS (
      SELECT c.id, c.parent_id, 1 AS depth FROM crm.companies c
        WHERE c.id = NEW.parent_id AND c.tenant_id = NEW.tenant_id
      UNION ALL
      SELECT c.id, c.parent_id, up.depth + 1 FROM crm.companies c
        JOIN up ON c.id = up.parent_id
        WHERE c.tenant_id = NEW.tenant_id AND up.depth < 10000
    )
    SELECT 1 FROM up WHERE up.id = NEW.id
  ) THEN
    RAISE EXCEPTION 'An account cannot sit under itself or one of its own child accounts';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION crm.companies_no_cycle() FROM PUBLIC;

-- Name sorts after the live BEFORE triggers (a_check_links, a_check_tags, b_route_company, c_check_custom)
DROP TRIGGER IF EXISTS companies_no_cycle ON crm.companies;
CREATE TRIGGER companies_no_cycle BEFORE INSERT OR UPDATE OF parent_id ON crm.companies
  FOR EACH ROW EXECUTE FUNCTION crm.companies_no_cycle();
