-- Layer 3: Equity Network (Migrations 3101-3150)
-- Ownership, spawning, and equity tracking
-- Migration: 3101

CREATE SCHEMA IF NOT EXISTS equity;

-- Ownership stakes
CREATE TABLE equity.ownership_stakes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  owner_id uuid REFERENCES auth.users(id),
  owner_name text NOT NULL,
  percentage_owned numeric(5,2) NOT NULL CHECK (percentage_owned > 0 AND percentage_owned <= 100),
  stake_type text NOT NULL CHECK (stake_type IN ('founder', 'ai', 'investor', 'employee')),
  equity_class text NOT NULL,
  acquired_at timestamptz NOT NULL DEFAULT now(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(company_id, owner_name, stake_type)
);

CREATE INDEX idx_ownership_stakes_company ON equity.ownership_stakes(company_id);
CREATE INDEX idx_ownership_stakes_owner ON equity.ownership_stakes(owner_id);
CREATE INDEX idx_ownership_stakes_stake_type ON equity.ownership_stakes(stake_type);

-- Auto-update timestamp
CREATE OR REPLACE FUNCTION equity.update_ownership_stakes_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER ownership_stakes_update_timestamp
BEFORE UPDATE ON equity.ownership_stakes
FOR EACH ROW
EXECUTE FUNCTION equity.update_ownership_stakes_timestamp();
