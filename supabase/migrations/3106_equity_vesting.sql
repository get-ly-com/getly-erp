-- Equity vesting schedules
-- Migration: 3106

CREATE TABLE equity.equity_vesting (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  owner_id uuid NOT NULL REFERENCES auth.users(id),
  vesting_schedule jsonb NOT NULL,
  cliff_months integer NOT NULL CHECK (cliff_months >= 0),
  total_vesting_months integer NOT NULL CHECK (total_vesting_months > cliff_months),
  vested_amount numeric(15,2) DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(company_id, owner_id)
);

CREATE INDEX idx_equity_vesting_company ON equity.equity_vesting(company_id);
CREATE INDEX idx_equity_vesting_owner ON equity.equity_vesting(owner_id);

-- Auto-update timestamp
CREATE OR REPLACE FUNCTION equity.update_equity_vesting_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER equity_vesting_update_timestamp
BEFORE UPDATE ON equity.equity_vesting
FOR EACH ROW
EXECUTE FUNCTION equity.update_equity_vesting_timestamp();

-- Enable RLS
ALTER TABLE equity.equity_vesting ENABLE ROW LEVEL SECURITY;

CREATE POLICY equity_vesting_via_company ON equity.equity_vesting
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY equity_vesting_service_role ON equity.equity_vesting
  FOR ALL USING (auth.role() = 'service_role');
