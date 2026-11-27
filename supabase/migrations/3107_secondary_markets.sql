-- Secondary market transactions
-- Migration: 3107

CREATE TABLE equity.secondary_markets (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  seller_company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  buyer_company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  equity_percentage numeric(5,2) NOT NULL CHECK (equity_percentage > 0 AND equity_percentage <= 100),
  transaction_price numeric(15,2) NOT NULL,
  transaction_date timestamptz NOT NULL DEFAULT now(),
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'completed', 'cancelled')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_secondary_markets_seller ON equity.secondary_markets(seller_company_id);
CREATE INDEX idx_secondary_markets_buyer ON equity.secondary_markets(buyer_company_id);
CREATE INDEX idx_secondary_markets_status ON equity.secondary_markets(status);

-- Auto-update timestamp
CREATE OR REPLACE FUNCTION equity.update_secondary_markets_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER secondary_markets_update_timestamp
BEFORE UPDATE ON equity.secondary_markets
FOR EACH ROW
EXECUTE FUNCTION equity.update_secondary_markets_timestamp();

-- Enable RLS
ALTER TABLE equity.secondary_markets ENABLE ROW LEVEL SECURITY;

CREATE POLICY secondary_markets_via_seller ON equity.secondary_markets
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = seller_company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY secondary_markets_via_buyer ON equity.secondary_markets
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = buyer_company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY secondary_markets_service_role ON equity.secondary_markets
  FOR ALL USING (auth.role() = 'service_role');
