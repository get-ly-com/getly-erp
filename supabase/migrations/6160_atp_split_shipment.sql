-- 6160: Available-to-promise (ATP) log.
-- Each promise the company makes is saved here with the inputs it was based on, so a promised date can be traced later.
-- The rules live in backend/services/inventory-service/atp-calc.js. Split shipment plans are not saved.
-- Nothing in this file changes stock, orders or receipts.

CREATE TABLE IF NOT EXISTS inventory.atp_promises (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  requested_qty NUMERIC NOT NULL CHECK (requested_qty > 0),
  promised_qty NUMERIC NOT NULL CHECK (promised_qty >= 0),
  promised_date DATE,
  status TEXT NOT NULL CHECK (status IN ('promised', 'partial', 'none')),
  inputs JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_by UUID DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS atp_promises_tenant_item_idx
  ON inventory.atp_promises (tenant_id, item_id, created_at DESC);

ALTER TABLE inventory.atp_promises ENABLE ROW LEVEL SECURITY;

CREATE POLICY atp_promises_view ON inventory.atp_promises FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'stock')));

CREATE POLICY atp_promises_insert ON inventory.atp_promises FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'manager', 'stock')));

GRANT SELECT, INSERT ON inventory.atp_promises TO authenticated;
