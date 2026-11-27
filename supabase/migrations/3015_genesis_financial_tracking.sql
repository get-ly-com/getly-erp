-- Genesis financial tracking and metrics
-- Migration: 3015

CREATE TABLE genesis.company_metrics (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL UNIQUE REFERENCES genesis.companies(id) ON DELETE CASCADE,
  monthly_revenue numeric(15,2) DEFAULT 0,
  monthly_expenses numeric(15,2) DEFAULT 0,
  monthly_profit numeric(15,2) DEFAULT 0,
  runway_months integer DEFAULT 0,
  burn_rate numeric(15,2) DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_company_metrics_company ON genesis.company_metrics(company_id);

-- Auto-update timestamp
CREATE OR REPLACE FUNCTION genesis.update_company_metrics_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER company_metrics_update_timestamp
BEFORE UPDATE ON genesis.company_metrics
FOR EACH ROW
EXECUTE FUNCTION genesis.update_company_metrics_timestamp();

-- Enable RLS
ALTER TABLE genesis.company_metrics ENABLE ROW LEVEL SECURITY;

CREATE POLICY company_metrics_via_company ON genesis.company_metrics
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY company_metrics_service_role ON genesis.company_metrics
  FOR ALL USING (auth.role() = 'service_role');
