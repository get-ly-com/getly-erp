-- Accounts payable checks: reviews of suspected duplicate supplier invoices
-- Migration 6210: accounting.ap_duplicate_reviews. A person marks a flagged pair as dismissed (not a duplicate)
-- or confirmed (a real duplicate); dismissed pairs are left out of later duplicate checks.
-- Duplicate scoring and the early-payment discount plan are computed in the service (ap-checks-calc.js); no tables.
-- NOT APPLIED. Live database apply needs the founder's yes.

CREATE TABLE IF NOT EXISTS accounting.ap_duplicate_reviews (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  invoice_a TEXT NOT NULL,
  invoice_b TEXT NOT NULL,
  pair_key TEXT NOT NULL,
  decision TEXT NOT NULL CHECK (decision IN ('dismissed', 'confirmed')),
  score INTEGER CHECK (score BETWEEN 0 AND 100),
  rule TEXT,
  note TEXT,
  reviewed_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (invoice_a <> invoice_b),
  CONSTRAINT ap_duplicate_reviews_one_per_pair UNIQUE (tenant_id, pair_key)
);

CREATE INDEX IF NOT EXISTS ap_duplicate_reviews_tenant_idx ON accounting.ap_duplicate_reviews (tenant_id, decision);

ALTER TABLE accounting.ap_duplicate_reviews ENABLE ROW LEVEL SECURITY;
CREATE POLICY ap_duplicate_reviews_view ON accounting.ap_duplicate_reviews FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));
CREATE POLICY ap_duplicate_reviews_insert ON accounting.ap_duplicate_reviews FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY ap_duplicate_reviews_update ON accounting.ap_duplicate_reviews FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY ap_duplicate_reviews_delete ON accounting.ap_duplicate_reviews FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin')));

GRANT SELECT, INSERT, UPDATE, DELETE ON accounting.ap_duplicate_reviews TO authenticated;
