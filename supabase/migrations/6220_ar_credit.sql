-- Accounts receivable credit scores and collection actions
-- Migration 6220: accounting.credit_score_snapshots (saved rule-based scores) and
-- accounting.collection_action_log (what was done about each overdue invoice).
-- Scores are worked out by plain rules in the accounting service (ar-credit-calc.js). No AI.
-- Reads accounting.invoices, accounting.customers and accounting.invoice_disputes; does not change them.
-- NOT APPLIED. Live database apply needs the founder's yes.

CREATE TABLE IF NOT EXISTS accounting.credit_score_snapshots (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  customer_id UUID NOT NULL REFERENCES accounting.customers(id) ON DELETE CASCADE,
  as_of DATE NOT NULL,
  score SMALLINT NOT NULL CHECK (score BETWEEN 0 AND 100),
  band TEXT NOT NULL CHECK (band IN ('A', 'B', 'C', 'D', 'E')),
  suggested_limit NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (suggested_limit >= 0),
  reasons JSONB NOT NULL DEFAULT '[]'::jsonb,
  metrics JSONB NOT NULL DEFAULT '{}'::jsonb,
  note TEXT,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS accounting.collection_action_log (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  invoice_id UUID NOT NULL REFERENCES accounting.invoices(id) ON DELETE CASCADE,
  customer_id UUID REFERENCES accounting.customers(id) ON DELETE SET NULL,
  action TEXT NOT NULL CHECK (action IN ('reminder', 'call', 'stop_supply', 'escalate', 'resolve_dispute', 'other')),
  suggested_action TEXT CHECK (suggested_action IN ('reminder', 'call', 'stop_supply', 'escalate', 'resolve_dispute')),
  value_at_risk NUMERIC(14,2) CHECK (value_at_risk >= 0),
  note TEXT,
  next_date DATE,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS credit_score_snapshots_customer_idx ON accounting.credit_score_snapshots (tenant_id, customer_id, as_of DESC);
CREATE INDEX IF NOT EXISTS collection_action_log_invoice_idx ON accounting.collection_action_log (tenant_id, invoice_id, created_at DESC);
CREATE INDEX IF NOT EXISTS collection_action_log_customer_idx ON accounting.collection_action_log (tenant_id, customer_id, created_at DESC);

-- Snapshots and the action log are a history: people can add and read, not change. Owners can delete.
ALTER TABLE accounting.credit_score_snapshots ENABLE ROW LEVEL SECURITY;
CREATE POLICY credit_score_snapshots_view ON accounting.credit_score_snapshots FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));
CREATE POLICY credit_score_snapshots_insert ON accounting.credit_score_snapshots FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY credit_score_snapshots_delete ON accounting.credit_score_snapshots FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin')));

ALTER TABLE accounting.collection_action_log ENABLE ROW LEVEL SECURITY;
CREATE POLICY collection_action_log_view ON accounting.collection_action_log FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));
CREATE POLICY collection_action_log_insert ON accounting.collection_action_log FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY collection_action_log_delete ON accounting.collection_action_log FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin')));

GRANT SELECT, INSERT, DELETE ON accounting.credit_score_snapshots TO authenticated;
GRANT SELECT, INSERT, DELETE ON accounting.collection_action_log TO authenticated;
