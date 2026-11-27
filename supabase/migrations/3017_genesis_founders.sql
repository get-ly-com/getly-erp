-- Genesis founder and team assignment
-- Migration: 3017

CREATE TABLE genesis.company_founders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id),
  role text NOT NULL,
  equity_percentage numeric(5,2) DEFAULT 0,
  appointed_at timestamptz NOT NULL DEFAULT now(),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(company_id, user_id)
);

CREATE INDEX idx_company_founders_company ON genesis.company_founders(company_id);
CREATE INDEX idx_company_founders_user ON genesis.company_founders(user_id);

-- Enable RLS
ALTER TABLE genesis.company_founders ENABLE ROW LEVEL SECURITY;

CREATE POLICY company_founders_via_company ON genesis.company_founders
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY company_founders_service_role ON genesis.company_founders
  FOR ALL USING (auth.role() = 'service_role');
