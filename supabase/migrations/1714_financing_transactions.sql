-- Phase 3: Financing Transaction Tracking
-- Migration 1714: Create supply_chain.financing_transactions for audit trail
-- Tracks all financing decisions, disbursements, and repayments
-- Applied: 2026-11-26

CREATE TABLE IF NOT EXISTS supply_chain.financing_transactions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  -- Link to core entities
  invoice_id uuid NOT NULL REFERENCES supply_chain.invoices(id) ON DELETE CASCADE,
  payment_schedule_id uuid REFERENCES supply_chain.payment_schedules(id) ON DELETE SET NULL,
  finance_pool_id uuid NOT NULL REFERENCES supply_chain.invoice_finance_pools(id) ON DELETE CASCADE,

  -- Transaction details
  transaction_type text NOT NULL CHECK (transaction_type IN (
    'finance_approval', 'discount_applied', 'funds_disbursed', 'payment_received',
    'payment_scheduled', 'repayment', 'default', 'reversal', 'adjustment'
  )),

  -- Amount changes
  amount money NOT NULL,
  balance_before money NOT NULL,
  balance_after money NOT NULL,

  -- Financing specific
  discount_rate numeric(5,2),
  discount_amount money,

  -- Payment info
  payment_method text,
  reference_number text,

  -- Status
  status text NOT NULL DEFAULT 'completed' CHECK (status IN ('pending', 'completed', 'failed', 'reversed')),

  -- Audit trail
  initiated_by_user_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  initiated_by_name text,
  approved_by_user_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  approved_by_name text,

  -- Notes and metadata
  notes text,
  metadata jsonb DEFAULT '{}'::jsonb,

  -- Timestamps
  transaction_date timestamptz NOT NULL DEFAULT now(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_financing_trans_tenant ON supply_chain.financing_transactions(tenant_id);
CREATE INDEX idx_financing_trans_invoice ON supply_chain.financing_transactions(invoice_id);
CREATE INDEX idx_financing_trans_pool ON supply_chain.financing_transactions(finance_pool_id);
CREATE INDEX idx_financing_trans_schedule ON supply_chain.financing_transactions(payment_schedule_id);
CREATE INDEX idx_financing_trans_type ON supply_chain.financing_transactions(transaction_type);
CREATE INDEX idx_financing_trans_date ON supply_chain.financing_transactions(transaction_date);
CREATE INDEX idx_financing_trans_created ON supply_chain.financing_transactions(created_at);

-- Trigger to update updated_at
CREATE OR REPLACE FUNCTION supply_chain.update_financing_transactions_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER financing_transactions_update_timestamp
BEFORE UPDATE ON supply_chain.financing_transactions
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_financing_transactions_timestamp();

-- Function to get transaction history for an invoice
CREATE OR REPLACE FUNCTION supply_chain.get_invoice_transaction_history(p_invoice_id uuid)
RETURNS TABLE(
  transaction_id uuid,
  transaction_type text,
  amount money,
  balance_before money,
  balance_after money,
  status text,
  transaction_date timestamptz,
  initiated_by_name text
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    ft.id,
    ft.transaction_type,
    ft.amount,
    ft.balance_before,
    ft.balance_after,
    ft.status,
    ft.transaction_date,
    ft.initiated_by_name
  FROM supply_chain.financing_transactions ft
  WHERE ft.invoice_id = p_invoice_id
  ORDER BY ft.transaction_date DESC;
END;
$$ LANGUAGE plpgsql;

-- RLS Policies
ALTER TABLE supply_chain.financing_transactions ENABLE ROW LEVEL SECURITY;

CREATE POLICY financing_trans_view ON supply_chain.financing_transactions FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid()));

CREATE POLICY financing_trans_insert ON supply_chain.financing_transactions FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

CREATE POLICY financing_trans_update ON supply_chain.financing_transactions FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner', 'manager')));

CREATE POLICY financing_trans_delete ON supply_chain.financing_transactions FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM auth.members WHERE user_id = auth.uid() AND role IN ('owner')));

-- Grant permissions
GRANT SELECT ON supply_chain.financing_transactions TO authenticated;
GRANT INSERT, UPDATE, DELETE ON supply_chain.financing_transactions TO authenticated;
GRANT EXECUTE ON FUNCTION supply_chain.get_invoice_transaction_history TO authenticated;
