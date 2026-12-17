-- Migration 6170: nurture step ledger for lead nurture drips.
-- The calc (backend/services/crm-service/lead-nurture-calc.js) decides which steps are due. The sender records
-- each step here after it goes out. The unique key makes a step impossible to send twice to the same lead.
-- Lead scoring needs no table: scores are computed from the lead and its signals and returned with their reasons.
-- Tenant-scoped with RLS through public.tenant_members, same pattern as 454_compliance_controls_evidence.sql.
-- Not applied to any database.

CREATE SCHEMA IF NOT EXISTS crm;

CREATE TABLE IF NOT EXISTS crm.lead_nurture_sends (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  lead_id UUID NOT NULL REFERENCES crm.leads(id) ON DELETE CASCADE,
  sequence_key TEXT NOT NULL CHECK (length(sequence_key) BETWEEN 1 AND 120),
  step_index INT NOT NULL CHECK (step_index >= 0),
  due_at TIMESTAMPTZ NOT NULL,
  sent_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  CONSTRAINT lead_nurture_sends_once_per_lead UNIQUE (tenant_id, lead_id, sequence_key, step_index)
);

CREATE INDEX IF NOT EXISTS lead_nurture_sends_lead_idx ON crm.lead_nurture_sends (tenant_id, lead_id, sequence_key);

ALTER TABLE crm.lead_nurture_sends ENABLE ROW LEVEL SECURITY;

CREATE POLICY lead_nurture_sends_view ON crm.lead_nurture_sends FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'sales')));
CREATE POLICY lead_nurture_sends_insert ON crm.lead_nurture_sends FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'sales')));
CREATE POLICY lead_nurture_sends_delete ON crm.lead_nurture_sends FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));
