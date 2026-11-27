-- Genesis startup metrics and KPIs
-- Migration: 3020

CREATE TABLE genesis.startup_metrics (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL UNIQUE REFERENCES genesis.companies(id) ON DELETE CASCADE,
  mrr numeric(15,2) DEFAULT 0,
  arr numeric(15,2) DEFAULT 0,
  churn_rate numeric(5,2) DEFAULT 0,
  customer_acquisition_cost numeric(10,2) DEFAULT 0,
  lifetime_value numeric(15,2) DEFAULT 0,
  burn_rate numeric(15,2) DEFAULT 0,
  runway_months integer DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_startup_metrics_company ON genesis.startup_metrics(company_id);

-- Auto-update timestamp
CREATE OR REPLACE FUNCTION genesis.update_startup_metrics_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER startup_metrics_update_timestamp
BEFORE UPDATE ON genesis.startup_metrics
FOR EACH ROW
EXECUTE FUNCTION genesis.update_startup_metrics_timestamp();

-- Enable RLS
ALTER TABLE genesis.startup_metrics ENABLE ROW LEVEL SECURITY;

CREATE POLICY startup_metrics_via_company ON genesis.startup_metrics
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY startup_metrics_service_role ON genesis.startup_metrics
  FOR ALL USING (auth.role() = 'service_role');
