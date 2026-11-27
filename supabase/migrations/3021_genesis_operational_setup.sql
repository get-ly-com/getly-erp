-- Genesis operational setup and processes
-- Migration: 3021

CREATE TABLE genesis.operational_setup (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL UNIQUE REFERENCES genesis.companies(id) ON DELETE CASCADE,
  business_model text NOT NULL,
  core_operations jsonb DEFAULT '{}'::jsonb,
  supply_chain_model text,
  fulfillment_model text,
  customer_support_model text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_operational_setup_company ON genesis.operational_setup(company_id);

-- Auto-update timestamp
CREATE OR REPLACE FUNCTION genesis.update_operational_setup_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER operational_setup_update_timestamp
BEFORE UPDATE ON genesis.operational_setup
FOR EACH ROW
EXECUTE FUNCTION genesis.update_operational_setup_timestamp();

-- Enable RLS
ALTER TABLE genesis.operational_setup ENABLE ROW LEVEL SECURITY;

CREATE POLICY operational_setup_via_company ON genesis.operational_setup
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY operational_setup_service_role ON genesis.operational_setup
  FOR ALL USING (auth.role() = 'service_role');
