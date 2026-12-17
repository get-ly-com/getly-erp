-- Accounts payable fraud signal scoring (batch 4 gap register item, Accounts Payable, MEDIUM priority).
-- Plain deterministic rules, same approach as ap-checks (6210) and audit-sampling: no AI/LLM calls.
-- Scoring itself happens in the service (ap-fraud-calc.js) from data already in accounting.bills,
-- accounting.ap_approval_rules and accounting.sod_activity (which already logs vendor bank changes via
-- the sod_check_vendor_bank trigger on accounting.ap_vendor_terms); this migration only adds:
--   accounting.ap_fraud_reviews    a person's decision (cleared/escalated) on a flagged bill
--   accounting.ap_fraud_employee_matches(p_tenant)   owner/admin-only cross-schema check of vendor
--                                   address against hr.personal_details, same pattern as hr.pay_equity_source
--                                   (6290): security definer, empty search_path, 42501 for anyone else.
-- Tenant-scoped, RLS through public.tenant_members. Additive only.
-- Undo: drop function accounting.ap_fraud_employee_matches(uuid); drop table accounting.ap_fraud_reviews;

CREATE TABLE IF NOT EXISTS accounting.ap_fraud_reviews (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  bill_id UUID NOT NULL,
  decision TEXT NOT NULL CHECK (decision IN ('cleared', 'escalated')),
  score INTEGER CHECK (score BETWEEN 0 AND 100),
  rules TEXT[],
  note TEXT CHECK (note IS NULL OR char_length(note) <= 2000),
  reviewed_by UUID DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT ap_fraud_reviews_one_per_bill UNIQUE (tenant_id, bill_id)
);

CREATE INDEX IF NOT EXISTS ap_fraud_reviews_tenant_idx ON accounting.ap_fraud_reviews (tenant_id, decision);

ALTER TABLE accounting.ap_fraud_reviews ENABLE ROW LEVEL SECURITY;

-- Read: owner, admin, accountant, viewer. Write: owner, admin, accountant. Delete: owner, admin.
-- Same roles and split as accounting.ap_duplicate_reviews (6210).
CREATE POLICY ap_fraud_reviews_view ON accounting.ap_fraud_reviews FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));
CREATE POLICY ap_fraud_reviews_insert ON accounting.ap_fraud_reviews FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY ap_fraud_reviews_update ON accounting.ap_fraud_reviews FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY ap_fraud_reviews_delete ON accounting.ap_fraud_reviews FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin')));

GRANT SELECT, INSERT, UPDATE, DELETE ON accounting.ap_fraud_reviews TO authenticated;

-- Vendors whose address matches a current employee's home address: a classic fake-vendor / ghost-employee
-- signal. Owners and admins only, same restriction as hr.pay_equity_source (6290) for the same reason:
-- this joins a vendor record to an individual employee's personal address.
CREATE OR REPLACE FUNCTION accounting.ap_fraud_employee_matches(p_tenant UUID)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members
                 WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin')) THEN
    RAISE EXCEPTION 'Only owners and admins can see vendor/employee matches' USING ERRCODE = '42501';
  END IF;

  RETURN COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
      'vendor_id', v.id,
      'vendor_name', v.name,
      'vendor_address', v.address,
      'employee_id', e.id,
      'employee_name', btrim(coalesce(e.first_name, '') || ' ' || coalesce(e.last_name, '')),
      'employee_address', nullif(btrim(
        coalesce(pd.address_line1, '') || ' ' || coalesce(pd.address_line2, '') || ' ' ||
        coalesce(pd.city, '') || ' ' || coalesce(pd.postcode, '') || ' ' || coalesce(pd.country, '')
      ), '')
    ) ORDER BY v.name)
    FROM accounting.vendors v
    JOIN hr.personal_details pd ON pd.tenant_id = v.tenant_id
    JOIN hr.employees e ON e.id = pd.employee_id AND e.tenant_id = v.tenant_id
    WHERE v.tenant_id = p_tenant
      AND v.is_active IS NOT FALSE
      AND (e.end_date IS NULL OR e.end_date >= current_date)
      AND v.address IS NOT NULL AND char_length(btrim(v.address)) >= 6
      AND lower(regexp_replace(v.address, '[^a-zA-Z0-9]+', ' ', 'g')) = lower(regexp_replace(
        coalesce(pd.address_line1, '') || ' ' || coalesce(pd.address_line2, '') || ' ' ||
        coalesce(pd.city, '') || ' ' || coalesce(pd.postcode, '') || ' ' || coalesce(pd.country, ''),
        '[^a-zA-Z0-9]+', ' ', 'g'))
  ), '[]'::jsonb);
END;
$$;

REVOKE ALL ON FUNCTION accounting.ap_fraud_employee_matches(uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION accounting.ap_fraud_employee_matches(uuid) TO authenticated;

NOTIFY pgrst, 'reload schema';
