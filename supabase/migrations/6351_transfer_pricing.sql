-- Transfer pricing compliance, on top of the multi-entity consolidation already live
-- (accounting.legal_entities, accounting.intercompany_relationships, accounting.intercompany_entries,
-- accounting.intercompany_invoices, and consolidation.js). None of those is duplicated here.
--
-- accounting.intercompany_relationships already has a transfer_price_type and a single
-- transfer_price_markup per entity pair, but that is one point value rather than an approved RANGE,
-- carries no currency and no documentation, and nothing ever checks a real invoice against it. The
-- actual intercompany invoices/entries this needs to check (accounting.intercompany_invoices,
-- accounting.intercompany_entries) key off from_tenant/to_tenant - the companies in the group - not
-- off legal_entities' selling_entity_id/buying_entity_id, which are frequently null in practice. So
-- the new tables below key off the same (from_tenant, to_tenant) pair the invoices/entries already use,
-- rather than legal_entities, so a check run can actually match a policy to the invoice it is checking.
--
-- accounting.transfer_pricing_policies: one row per (from_tenant, to_tenant) pair - method, an
-- approved markup RANGE (not a single value), currency, and master-file/local-file style
-- documentation fields (functional analysis notes, a comparable-data reference).
--
-- accounting.transfer_pricing_checks: the result of running an intercompany invoice's implied markup
-- against its pair's policy. Nothing in the ledger stores an intercompany transaction's cost basis
-- (what it cost the selling entity to provide), so the implied markup cannot be derived from the
-- ledger alone - the cost_basis on each row is supplied by whoever runs the check (from their
-- costing/COGS records), the same number a transfer-pricing file would show by hand. Kept as its own
-- table, not bolted onto intercompany_invoices, since not every invoice is reviewed and a given
-- invoice can be re-checked (e.g. a corrected cost basis) without losing the earlier result.
--
-- Rules only, no AI. Reads accounting.intercompany_invoices/intercompany_relationships; does not
-- change them. RLS roles: owner, admin, accountant, viewer only, same as the rest of this group.
-- NOT APPLIED. Live database apply needs the founder's yes.

CREATE TABLE IF NOT EXISTS accounting.transfer_pricing_policies (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  from_tenant UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  to_tenant UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  method TEXT NOT NULL CHECK (method IN ('cup', 'cost_plus', 'resale_minus', 'markup_pct')),
  approved_markup_min NUMERIC(9, 2) NOT NULL,
  approved_markup_max NUMERIC(9, 2) NOT NULL CHECK (approved_markup_max > approved_markup_min),
  currency_code TEXT NOT NULL DEFAULT 'USD' CHECK (char_length(currency_code) = 3),
  functional_analysis_notes TEXT CHECK (functional_analysis_notes IS NULL OR char_length(functional_analysis_notes) <= 8000),
  comparable_data_reference TEXT CHECK (comparable_data_reference IS NULL OR char_length(comparable_data_reference) <= 2000),
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (from_tenant <> to_tenant)
);

-- One active policy per direction of a pair; a superseding policy must deactivate the old one first.
CREATE UNIQUE INDEX IF NOT EXISTS transfer_pricing_policies_one_active_per_pair
  ON accounting.transfer_pricing_policies (from_tenant, to_tenant) WHERE is_active;
CREATE INDEX IF NOT EXISTS transfer_pricing_policies_pair_idx
  ON accounting.transfer_pricing_policies (from_tenant, to_tenant);

CREATE TABLE IF NOT EXISTS accounting.transfer_pricing_checks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  policy_id UUID NOT NULL REFERENCES accounting.transfer_pricing_policies(id) ON DELETE CASCADE,
  intercompany_invoice_id UUID NOT NULL REFERENCES accounting.intercompany_invoices(id) ON DELETE CASCADE,
  invoice_amount NUMERIC(14, 2) NOT NULL,
  cost_basis NUMERIC(14, 2) NOT NULL CHECK (cost_basis > 0),
  markup_pct NUMERIC(9, 2) NOT NULL,
  in_range BOOLEAN NOT NULL,
  flagged BOOLEAN NOT NULL,
  reviewer_note TEXT CHECK (reviewer_note IS NULL OR char_length(reviewer_note) <= 2000),
  checked_by UUID REFERENCES auth.users(id) ON DELETE SET NULL DEFAULT auth.uid(),
  checked_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS transfer_pricing_checks_policy_idx ON accounting.transfer_pricing_checks (policy_id, checked_at);
CREATE INDEX IF NOT EXISTS transfer_pricing_checks_invoice_idx ON accounting.transfer_pricing_checks (intercompany_invoice_id);
CREATE INDEX IF NOT EXISTS transfer_pricing_checks_flagged_idx ON accounting.transfer_pricing_checks (policy_id) WHERE flagged;

-- A tenant can see a policy, or a check run against it, whenever it is on either side of the pair -
-- the seller and the buyer both need to see the arm's-length terms and the check history that applies
-- to them. Only an accountant/admin/owner on the FROM side (the policy owner, same convention as
-- accounting.intercompany_relationships) may write the policy or log a check against it; owners may
-- delete. A viewer on either side can read but never write.
ALTER TABLE accounting.transfer_pricing_policies ENABLE ROW LEVEL SECURITY;

CREATE POLICY transfer_pricing_policies_view ON accounting.transfer_pricing_policies FOR SELECT
  USING (
    from_tenant IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer'))
    OR to_tenant IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer'))
  );
CREATE POLICY transfer_pricing_policies_insert ON accounting.transfer_pricing_policies FOR INSERT
  WITH CHECK (from_tenant IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY transfer_pricing_policies_update ON accounting.transfer_pricing_policies FOR UPDATE
  USING (from_tenant IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')))
  WITH CHECK (from_tenant IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY transfer_pricing_policies_delete ON accounting.transfer_pricing_policies FOR DELETE
  USING (from_tenant IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin')));

GRANT SELECT, INSERT, UPDATE, DELETE ON accounting.transfer_pricing_policies TO authenticated;

ALTER TABLE accounting.transfer_pricing_checks ENABLE ROW LEVEL SECURITY;

CREATE POLICY transfer_pricing_checks_view ON accounting.transfer_pricing_checks FOR SELECT
  USING (
    policy_id IN (
      SELECT id FROM accounting.transfer_pricing_policies
      WHERE from_tenant IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer'))
         OR to_tenant IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer'))
    )
  );
CREATE POLICY transfer_pricing_checks_insert ON accounting.transfer_pricing_checks FOR INSERT
  WITH CHECK (
    policy_id IN (
      SELECT id FROM accounting.transfer_pricing_policies
      WHERE from_tenant IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant'))
    )
  );
CREATE POLICY transfer_pricing_checks_delete ON accounting.transfer_pricing_checks FOR DELETE
  USING (
    policy_id IN (
      SELECT id FROM accounting.transfer_pricing_policies
      WHERE from_tenant IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin'))
    )
  );

GRANT SELECT, INSERT, DELETE ON accounting.transfer_pricing_checks TO authenticated;
