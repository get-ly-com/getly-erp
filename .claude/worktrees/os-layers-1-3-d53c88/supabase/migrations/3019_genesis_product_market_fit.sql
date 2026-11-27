-- Genesis product-market fit tracking
-- Migration: 3019

CREATE TABLE genesis.product_market_fit (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL UNIQUE REFERENCES genesis.companies(id) ON DELETE CASCADE,
  target_market text NOT NULL,
  problem_statement text,
  solution_description text,
  key_features jsonb DEFAULT '[]'::jsonb,
  competitive_advantages jsonb DEFAULT '[]'::jsonb,
  go_to_market_strategy text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_product_market_fit_company ON genesis.product_market_fit(company_id);

-- Auto-update timestamp
CREATE OR REPLACE FUNCTION genesis.update_product_market_fit_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER product_market_fit_update_timestamp
BEFORE UPDATE ON genesis.product_market_fit
FOR EACH ROW
EXECUTE FUNCTION genesis.update_product_market_fit_timestamp();

-- Enable RLS
ALTER TABLE genesis.product_market_fit ENABLE ROW LEVEL SECURITY;

CREATE POLICY product_market_fit_via_company ON genesis.product_market_fit
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY product_market_fit_service_role ON genesis.product_market_fit
  FOR ALL USING (auth.role() = 'service_role');
