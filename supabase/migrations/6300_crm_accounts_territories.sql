-- Account hierarchy and sales territories for the CRM
-- Migration 6300. Reuses crm.companies (supabase-migration-014) as the accounts table and crm.leads (017).
-- Adds to crm.companies: parent_id (same-tenant, no loops), country, region, postcode, employee_count, territory_id.
-- Adds to crm.leads: industry, country, region, postcode, employee_count, territory_id.
-- New: crm.territories.
-- NOT APPLIED. Live database apply needs the founder's yes.

-- 1. Same-tenant key on companies so child tables can point at (tenant_id, id)
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'companies_tenant_id_id_key'
                   AND conrelid = 'crm.companies'::regclass) THEN
    ALTER TABLE crm.companies ADD CONSTRAINT companies_tenant_id_id_key UNIQUE (tenant_id, id);
  END IF;
END;
$$;

-- 2. Territories
CREATE TABLE IF NOT EXISTS crm.territories (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(trim(name)) > 0 AND length(name) <= 200),
  priority INT NOT NULL DEFAULT 100 CHECK (priority BETWEEN 0 AND 100000),
  owner_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  -- { countries[], regions[], postcode_prefixes[], industries[], size_bands[], account_ids[], catch_all }
  -- Checked and normalised by the CRM service (account-territory-calc.js)
  rules JSONB NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(rules) = 'object'),
  is_active BOOLEAN NOT NULL DEFAULT true,
  notes TEXT CHECK (length(notes) <= 2000),
  created_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, id)
);
CREATE UNIQUE INDEX IF NOT EXISTS uq_crm_territories_name ON crm.territories (tenant_id, lower(name));
CREATE INDEX IF NOT EXISTS idx_crm_territories_priority ON crm.territories (tenant_id, priority);
CREATE INDEX IF NOT EXISTS idx_crm_territories_owner ON crm.territories (owner_id);

-- A territory owner must be a member of the same company
CREATE OR REPLACE FUNCTION crm.territories_owner_is_member()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NEW.owner_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = NEW.tenant_id AND m.user_id = NEW.owner_id
  ) THEN
    RAISE EXCEPTION 'The territory owner must be a member of this company';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION crm.territories_owner_is_member() FROM PUBLIC;

DROP TRIGGER IF EXISTS territories_owner_is_member ON crm.territories;
CREATE TRIGGER territories_owner_is_member BEFORE INSERT OR UPDATE OF owner_id, tenant_id ON crm.territories
  FOR EACH ROW EXECUTE FUNCTION crm.territories_owner_is_member();

-- 3. New columns on the existing accounts (companies) and leads tables
ALTER TABLE crm.companies
  ADD COLUMN IF NOT EXISTS parent_id UUID,
  ADD COLUMN IF NOT EXISTS country TEXT CHECK (length(country) <= 100),
  ADD COLUMN IF NOT EXISTS region TEXT CHECK (length(region) <= 200),
  ADD COLUMN IF NOT EXISTS postcode TEXT CHECK (length(postcode) <= 20),
  ADD COLUMN IF NOT EXISTS employee_count INT CHECK (employee_count >= 0),
  ADD COLUMN IF NOT EXISTS territory_id UUID;

ALTER TABLE crm.leads
  ADD COLUMN IF NOT EXISTS industry TEXT CHECK (length(industry) <= 200),
  ADD COLUMN IF NOT EXISTS country TEXT CHECK (length(country) <= 100),
  ADD COLUMN IF NOT EXISTS region TEXT CHECK (length(region) <= 200),
  ADD COLUMN IF NOT EXISTS postcode TEXT CHECK (length(postcode) <= 20),
  ADD COLUMN IF NOT EXISTS employee_count INT CHECK (employee_count >= 0),
  ADD COLUMN IF NOT EXISTS territory_id UUID;

DO $$
BEGIN
  -- Same-tenant parent only. Deleting a parent detaches its children (only parent_id is cleared; Postgres 15+).
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'companies_parent_fkey' AND conrelid = 'crm.companies'::regclass) THEN
    ALTER TABLE crm.companies ADD CONSTRAINT companies_parent_fkey
      FOREIGN KEY (tenant_id, parent_id) REFERENCES crm.companies (tenant_id, id) ON DELETE SET NULL (parent_id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'companies_not_own_parent' AND conrelid = 'crm.companies'::regclass) THEN
    ALTER TABLE crm.companies ADD CONSTRAINT companies_not_own_parent CHECK (parent_id IS NULL OR parent_id <> id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'companies_territory_fkey' AND conrelid = 'crm.companies'::regclass) THEN
    ALTER TABLE crm.companies ADD CONSTRAINT companies_territory_fkey
      FOREIGN KEY (tenant_id, territory_id) REFERENCES crm.territories (tenant_id, id) ON DELETE SET NULL (territory_id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'leads_territory_fkey' AND conrelid = 'crm.leads'::regclass) THEN
    ALTER TABLE crm.leads ADD CONSTRAINT leads_territory_fkey
      FOREIGN KEY (tenant_id, territory_id) REFERENCES crm.territories (tenant_id, id) ON DELETE SET NULL (territory_id);
  END IF;
END;
$$;

CREATE INDEX IF NOT EXISTS idx_crm_companies_parent ON crm.companies (tenant_id, parent_id);
CREATE INDEX IF NOT EXISTS idx_crm_companies_territory ON crm.companies (tenant_id, territory_id);
CREATE INDEX IF NOT EXISTS idx_crm_leads_territory ON crm.leads (tenant_id, territory_id);

-- Rejects a parent that is the account itself or one of its descendants
CREATE OR REPLACE FUNCTION crm.companies_no_cycle()
RETURNS TRIGGER
LANGUAGE plpgsql SET search_path = ''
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

DROP TRIGGER IF EXISTS companies_no_cycle ON crm.companies;
CREATE TRIGGER companies_no_cycle BEFORE INSERT OR UPDATE OF parent_id ON crm.companies
  FOR EACH ROW EXECUTE FUNCTION crm.companies_no_cycle();

-- crm.companies and crm.leads already have table-wide grants (014, 017), which cover the new columns.

-- 4. Row level security on territories (roles from public.tenant_members: owner, admin, accountant, viewer)
ALTER TABLE crm.territories ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS territories_view ON crm.territories;
CREATE POLICY territories_view ON crm.territories FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members
    WHERE user_id = (select auth.uid()) AND role IN ('owner', 'admin', 'accountant', 'viewer')));

DROP POLICY IF EXISTS territories_insert ON crm.territories;
CREATE POLICY territories_insert ON crm.territories FOR INSERT TO authenticated
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members
    WHERE user_id = (select auth.uid()) AND role IN ('owner', 'admin')));

DROP POLICY IF EXISTS territories_update ON crm.territories;
CREATE POLICY territories_update ON crm.territories FOR UPDATE TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members
    WHERE user_id = (select auth.uid()) AND role IN ('owner', 'admin')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members
    WHERE user_id = (select auth.uid()) AND role IN ('owner', 'admin')));

DROP POLICY IF EXISTS territories_delete ON crm.territories;
CREATE POLICY territories_delete ON crm.territories FOR DELETE TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members
    WHERE user_id = (select auth.uid()) AND role IN ('owner', 'admin')));

GRANT SELECT, INSERT, UPDATE, DELETE ON crm.territories TO authenticated;
