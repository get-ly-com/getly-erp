-- Dividend tracking and payments
-- Migration: 3104

CREATE TABLE equity.dividend_tracking (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  owner_id uuid NOT NULL REFERENCES auth.users(id),
  period text NOT NULL,
  dividend_amount numeric(15,2) NOT NULL,
  payment_status text NOT NULL DEFAULT 'calculated' CHECK (payment_status IN ('calculated', 'approved', 'paid', 'failed')),
  paid_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(company_id, owner_id, period)
);

CREATE INDEX idx_dividend_tracking_company ON equity.dividend_tracking(company_id);
CREATE INDEX idx_dividend_tracking_owner ON equity.dividend_tracking(owner_id);
CREATE INDEX idx_dividend_tracking_period ON equity.dividend_tracking(period);
CREATE INDEX idx_dividend_tracking_status ON equity.dividend_tracking(payment_status);

-- Auto-update timestamp
CREATE OR REPLACE FUNCTION equity.update_dividend_tracking_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER dividend_tracking_update_timestamp
BEFORE UPDATE ON equity.dividend_tracking
FOR EACH ROW
EXECUTE FUNCTION equity.update_dividend_tracking_timestamp();

-- Enable RLS
ALTER TABLE equity.dividend_tracking ENABLE ROW LEVEL SECURITY;

CREATE POLICY dividend_tracking_via_company ON equity.dividend_tracking
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY dividend_tracking_service_role ON equity.dividend_tracking
  FOR ALL USING (auth.role() = 'service_role');
