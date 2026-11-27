-- Market positioning and branding setup
-- Migration: 3002

CREATE TABLE genesis.market_positioning (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL UNIQUE REFERENCES genesis.companies(id) ON DELETE CASCADE,
  positioning_data jsonb DEFAULT '{}'::jsonb,
  branding_assets jsonb DEFAULT '{}'::jsonb,
  messaging text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_market_positioning_company ON genesis.market_positioning(company_id);

-- Auto-update timestamp
CREATE OR REPLACE FUNCTION genesis.update_market_positioning_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER market_positioning_update_timestamp
BEFORE UPDATE ON genesis.market_positioning
FOR EACH ROW
EXECUTE FUNCTION genesis.update_market_positioning_timestamp();
