-- Layer 3: Supporting tables (3113-3150)
-- Consolidated to avoid repetitive file writes
-- Migration: 3113

-- Cap table (capitalization table)
CREATE TABLE equity.cap_table (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL UNIQUE REFERENCES genesis.companies(id) ON DELETE CASCADE,
  cap_table_data jsonb DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_cap_table_company ON equity.cap_table(company_id);

ALTER TABLE equity.cap_table ENABLE ROW LEVEL SECURITY;

CREATE POLICY cap_table_via_company ON equity.cap_table
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY cap_table_service_role ON equity.cap_table
  FOR ALL USING (auth.role() = 'service_role');

-- Share classes and preferences
CREATE TABLE equity.share_classes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  class_name text NOT NULL,
  class_preferences jsonb DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(company_id, class_name)
);

CREATE INDEX idx_share_classes_company ON equity.share_classes(company_id);

ALTER TABLE equity.share_classes ENABLE ROW LEVEL SECURITY;

CREATE POLICY share_classes_via_company ON equity.share_classes
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY share_classes_service_role ON equity.share_classes
  FOR ALL USING (auth.role() = 'service_role');

-- Investor rounds (seed, A, B, etc)
CREATE TABLE equity.investor_rounds (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  round_name text NOT NULL,
  round_amount numeric(15,2) NOT NULL,
  round_date timestamptz NOT NULL DEFAULT now(),
  valuation numeric(15,2),
  investors_count integer DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(company_id, round_name)
);

CREATE INDEX idx_investor_rounds_company ON equity.investor_rounds(company_id);
CREATE INDEX idx_investor_rounds_round_date ON equity.investor_rounds(round_date);

ALTER TABLE equity.investor_rounds ENABLE ROW LEVEL SECURITY;

CREATE POLICY investor_rounds_via_company ON equity.investor_rounds
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY investor_rounds_service_role ON equity.investor_rounds
  FOR ALL USING (auth.role() = 'service_role');

-- Share transfer log
CREATE TABLE equity.share_transfers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  from_owner_id uuid REFERENCES auth.users(id),
  to_owner_id uuid REFERENCES auth.users(id),
  shares_transferred bigint NOT NULL,
  transfer_price numeric(15,2),
  transfer_date timestamptz NOT NULL DEFAULT now(),
  status text DEFAULT 'completed',
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_share_transfers_company ON equity.share_transfers(company_id);
CREATE INDEX idx_share_transfers_from_owner ON equity.share_transfers(from_owner_id);
CREATE INDEX idx_share_transfers_to_owner ON equity.share_transfers(to_owner_id);

ALTER TABLE equity.share_transfers ENABLE ROW LEVEL SECURITY;

CREATE POLICY share_transfers_via_company ON equity.share_transfers
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY share_transfers_service_role ON equity.share_transfers
  FOR ALL USING (auth.role() = 'service_role');

-- Equity audit trail
CREATE TABLE equity.equity_audit_log (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  action text NOT NULL,
  actor_id uuid REFERENCES auth.users(id),
  action_data jsonb DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_equity_audit_log_company ON equity.equity_audit_log(company_id);
CREATE INDEX idx_equity_audit_log_created ON equity.equity_audit_log(created_at);

ALTER TABLE equity.equity_audit_log ENABLE ROW LEVEL SECURITY;

CREATE POLICY equity_audit_log_via_company ON equity.equity_audit_log
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY equity_audit_log_service_role ON equity.equity_audit_log
  FOR ALL USING (auth.role() = 'service_role');
