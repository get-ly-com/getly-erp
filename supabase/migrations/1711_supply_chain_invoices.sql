-- Phase 3: Supply Chain Invoicing
-- Migration 1711: Create supply_chain.invoices table for tracking supplier invoices
-- Core invoice data with financing eligibility tracking
-- Applied: 2026-11-26

CREATE TABLE IF NOT EXISTS supply_chain.invoices (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  network_id uuid NOT NULL REFERENCES supply_chain.networks(id) ON DELETE CASCADE,
  supplier_id uuid NOT NULL REFERENCES crm.companies(id) ON DELETE CASCADE,
  buyer_id uuid NOT NULL REFERENCES crm.companies(id) ON DELETE CASCADE,
  invoice_number text NOT NULL,
  invoice_date date NOT NULL,
  due_date date NOT NULL,
  issue_date timestamptz NOT NULL DEFAULT now(),

  -- Invoice amount and financing details
  total_amount money NOT NULL,
  tax_amount money DEFAULT 0,
  discount_applied money DEFAULT 0,
  net_amount money NOT NULL,
  currency text NOT NULL DEFAULT 'USD',

  -- Financing status
  status text NOT NULL DEFAULT 'pending' CHECK (status IN (
    'pending', 'submitted', 'approved', 'financed', 'partially_paid', 'paid', 'cancelled', 'disputed'
  )),

  -- Financing pool allocation
  finance_pool_id uuid REFERENCES supply_chain.invoice_finance_pools(id) ON DELETE SET NULL,
  finance_discount_rate numeric(5,2) DEFAULT 0, -- 1-2% typical discount
  finance_approved_amount money,
  financed_at timestamptz,

  -- Payment tracking
  paid_amount money DEFAULT 0,
  paid_at timestamptz,
  payment_method text,

  -- Document references
  po_number text,
  document_url text,
  metadata jsonb DEFAULT '{}'::jsonb,

  -- Timestamps
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  UNIQUE(tenant_id, invoice_number),
  CONSTRAINT valid_amounts CHECK (net_amount > 0 AND total_amount > 0)
);

CREATE INDEX idx_invoices_tenant ON supply_chain.invoices(tenant_id);
CREATE INDEX idx_invoices_network ON supply_chain.invoices(network_id);
CREATE INDEX idx_invoices_supplier ON supply_chain.invoices(supplier_id);
CREATE INDEX idx_invoices_buyer ON supply_chain.invoices(buyer_id);
CREATE INDEX idx_invoices_status ON supply_chain.invoices(status);
CREATE INDEX idx_invoices_finance_pool ON supply_chain.invoices(finance_pool_id);
CREATE INDEX idx_invoices_due_date ON supply_chain.invoices(due_date);
CREATE INDEX idx_invoices_created ON supply_chain.invoices(created_at);

-- Trigger to update updated_at
CREATE OR REPLACE FUNCTION supply_chain.update_invoices_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER invoices_update_timestamp
BEFORE UPDATE ON supply_chain.invoices
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_invoices_timestamp();

-- RLS Policies
ALTER TABLE supply_chain.invoices ENABLE ROW LEVEL SECURITY;

CREATE POLICY invoices_view ON supply_chain.invoices FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid()));

CREATE POLICY invoices_insert ON supply_chain.invoices FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

CREATE POLICY invoices_update ON supply_chain.invoices FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

CREATE POLICY invoices_delete ON supply_chain.invoices FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

-- Grant permissions
GRANT SELECT ON supply_chain.invoices TO authenticated;
GRANT INSERT, UPDATE, DELETE ON supply_chain.invoices TO authenticated;
