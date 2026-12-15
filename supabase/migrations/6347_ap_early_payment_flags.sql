-- Early payment discount optimization (gap register: Accounts Payable, MEDIUM priority)
-- Migration 6347: accounting.ap_early_payment_flags.
-- The discount plan itself (which open bills to pay early, ranked by annualised return, given available
-- cash) is computed in the service from accounting.bills and the existing vendor terms
-- (accounting.ap_vendor_terms / accounting.vendor_payment_terms + accounting.payment_terms) -- see
-- ap-checks-calc.js. This table only records the accountant's one-click "flag this bill for early
-- payment" action; it never moves money. Actually paying the flagged bill still goes through the
-- normal bill-pay flow.
-- NOT APPLIED. Live database apply needs the founder's yes.

CREATE TABLE IF NOT EXISTS accounting.ap_early_payment_flags (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  bill_id UUID NOT NULL REFERENCES accounting.bills(id) ON DELETE CASCADE,
  note TEXT,
  flagged_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT ap_early_payment_flags_one_per_bill UNIQUE (tenant_id, bill_id)
);

CREATE INDEX IF NOT EXISTS ap_early_payment_flags_tenant_idx ON accounting.ap_early_payment_flags (tenant_id, bill_id);

ALTER TABLE accounting.ap_early_payment_flags ENABLE ROW LEVEL SECURITY;
CREATE POLICY ap_early_payment_flags_view ON accounting.ap_early_payment_flags FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));
CREATE POLICY ap_early_payment_flags_insert ON accounting.ap_early_payment_flags FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY ap_early_payment_flags_update ON accounting.ap_early_payment_flags FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY ap_early_payment_flags_delete ON accounting.ap_early_payment_flags FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));

GRANT SELECT, INSERT, UPDATE, DELETE ON accounting.ap_early_payment_flags TO authenticated;
