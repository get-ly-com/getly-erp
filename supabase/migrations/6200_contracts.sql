-- Contract management: attach library clauses to a contract
-- Migration 6200: accounting.contract_clause_links.
-- Contracts, the clause library and obligations already exist in revenue.contracts, revenue.clauses and
-- revenue.contract_obligations (supabase-migration-070-revenue.sql). This migration adds only the missing
-- piece: an ordered list of library clauses linked to one contract. No second contracts table is made.
-- NOT APPLIED. Live database apply needs the founder's yes.

CREATE TABLE IF NOT EXISTS accounting.contract_clause_links (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  contract_id UUID NOT NULL REFERENCES revenue.contracts(id) ON DELETE CASCADE,
  clause_id UUID NOT NULL REFERENCES revenue.clauses(id) ON DELETE CASCADE,
  position INT NOT NULL CHECK (position >= 1),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (contract_id, clause_id)
);

CREATE INDEX IF NOT EXISTS contract_clause_links_contract_idx ON accounting.contract_clause_links (tenant_id, contract_id, position);
CREATE INDEX IF NOT EXISTS contract_clause_links_clause_idx ON accounting.contract_clause_links (clause_id);

-- The contract and the clause must belong to the same company as the link.
CREATE OR REPLACE FUNCTION accounting.contract_clause_link_same_tenant()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM revenue.contracts WHERE id = NEW.contract_id AND tenant_id = NEW.tenant_id) THEN
    RAISE EXCEPTION 'Contract not found';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM revenue.clauses WHERE id = NEW.clause_id AND tenant_id = NEW.tenant_id) THEN
    RAISE EXCEPTION 'Clause not found';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS contract_clause_links_same_tenant ON accounting.contract_clause_links;
CREATE TRIGGER contract_clause_links_same_tenant
  BEFORE INSERT OR UPDATE ON accounting.contract_clause_links
  FOR EACH ROW EXECUTE FUNCTION accounting.contract_clause_link_same_tenant();

ALTER TABLE accounting.contract_clause_links ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS contract_clause_links_view ON accounting.contract_clause_links;
CREATE POLICY contract_clause_links_view ON accounting.contract_clause_links FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));
DROP POLICY IF EXISTS contract_clause_links_insert ON accounting.contract_clause_links;
CREATE POLICY contract_clause_links_insert ON accounting.contract_clause_links FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
DROP POLICY IF EXISTS contract_clause_links_update ON accounting.contract_clause_links;
CREATE POLICY contract_clause_links_update ON accounting.contract_clause_links FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
DROP POLICY IF EXISTS contract_clause_links_delete ON accounting.contract_clause_links;
CREATE POLICY contract_clause_links_delete ON accounting.contract_clause_links FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));

GRANT SELECT, INSERT, UPDATE, DELETE ON accounting.contract_clause_links TO authenticated;
REVOKE ALL ON FUNCTION accounting.contract_clause_link_same_tenant() FROM public, anon, authenticated;
