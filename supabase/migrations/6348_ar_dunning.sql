-- Collections management: a configurable dunning ladder on top of migration 6220's AR credit work.
-- Migration 6220 already gave us accounting.credit_score_snapshots (rule-based credit scores) and
-- accounting.collection_action_log (a history of what was done about each overdue invoice), plus a
-- risk-ranked collections queue in the accounting service (ar-credit.js / ar-credit-calc.js).
-- Still missing, and added here: accounting.dunning_steps, a per-tenant configurable ladder
-- (reminder at X days overdue, call at Y, hold the account at Z, send to a collections agency at W).
-- The accounting service (ar-dunning.js / ar-dunning-calc.js) auto-advances accounts through the
-- ladder: it picks the furthest-along step each overdue invoice has reached and, the first time it
-- reaches a step, writes one accounting.collection_action_log row for it (reused, not duplicated).
-- Two columns are added to collection_action_log so an auto-written row can be told apart from a
-- person's own entry and tied back to the step that caused it.
-- Letter/email text is stored as plain content on dunning_steps and rendered into the action log's
-- note; this module never sends anything.
-- Rules only, no AI. Reads accounting.invoices and accounting.customers; does not change them.
-- NOT APPLIED. Live database apply needs the founder's yes.

CREATE TABLE IF NOT EXISTS accounting.dunning_steps (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  step_order SMALLINT NOT NULL CHECK (step_order > 0),
  days_overdue INTEGER NOT NULL CHECK (days_overdue >= 0),
  action TEXT NOT NULL CHECK (action IN ('reminder', 'call', 'hold', 'agency')),
  title TEXT NOT NULL CHECK (char_length(title) BETWEEN 1 AND 200),
  letter_template TEXT CHECK (letter_template IS NULL OR char_length(letter_template) <= 4000),
  active BOOLEAN NOT NULL DEFAULT true,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, step_order),
  UNIQUE (tenant_id, days_overdue)
);

CREATE INDEX IF NOT EXISTS dunning_steps_tenant_idx ON accounting.dunning_steps (tenant_id, days_overdue);

-- Tell an auto-advanced action apart from one a person logged by hand, and tie it to its step so a
-- re-run of the ladder never logs the same step twice for the same invoice.
ALTER TABLE accounting.collection_action_log
  ADD COLUMN IF NOT EXISTS source TEXT NOT NULL DEFAULT 'manual' CHECK (source IN ('manual', 'auto')),
  ADD COLUMN IF NOT EXISTS dunning_step_id UUID REFERENCES accounting.dunning_steps(id) ON DELETE SET NULL;

CREATE UNIQUE INDEX IF NOT EXISTS collection_action_log_one_per_step
  ON accounting.collection_action_log (invoice_id, dunning_step_id) WHERE dunning_step_id IS NOT NULL;

-- Ladder config: people can manage it like any other settings table. Owners can delete.
ALTER TABLE accounting.dunning_steps ENABLE ROW LEVEL SECURITY;
CREATE POLICY dunning_steps_view ON accounting.dunning_steps FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));
CREATE POLICY dunning_steps_insert ON accounting.dunning_steps FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY dunning_steps_update ON accounting.dunning_steps FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY dunning_steps_delete ON accounting.dunning_steps FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin')));

GRANT SELECT, INSERT, UPDATE, DELETE ON accounting.dunning_steps TO authenticated;
