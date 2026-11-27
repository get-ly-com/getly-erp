-- Bank account setup for new companies
-- Migration: 3004

CREATE TABLE genesis.bank_accounts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  bank_name text NOT NULL,
  account_number text NOT NULL,
  country_id uuid NOT NULL,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'verified', 'active', 'closed')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(company_id, account_number)
);

CREATE INDEX idx_bank_accounts_company ON genesis.bank_accounts(company_id);
CREATE INDEX idx_bank_accounts_country ON genesis.bank_accounts(country_id);
CREATE INDEX idx_bank_accounts_status ON genesis.bank_accounts(status);

-- Auto-update timestamp
CREATE OR REPLACE FUNCTION genesis.update_bank_accounts_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER bank_accounts_update_timestamp
BEFORE UPDATE ON genesis.bank_accounts
FOR EACH ROW
EXECUTE FUNCTION genesis.update_bank_accounts_timestamp();
