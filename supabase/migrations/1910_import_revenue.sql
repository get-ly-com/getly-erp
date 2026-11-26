-- Migration 1910: Pillar 2 - Revenue Recognition Engine (ASC 606)
CREATE TABLE IF NOT EXISTS import_revenue_contract (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id),
  customer_id uuid REFERENCES customers(id),
  contract_text text NOT NULL,
  parsed_terms jsonb NOT NULL,
  country text NOT NULL,
  industry text NOT NULL,
  total_contract_value numeric NOT NULL,
  created_at timestamp DEFAULT now()
);

CREATE TABLE IF NOT EXISTS import_revenue_performance_obligation (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id),
  contract_id uuid NOT NULL REFERENCES import_revenue_contract(id) ON DELETE CASCADE,
  description text NOT NULL,
  amount numeric NOT NULL,
  recognition_method text CHECK (recognition_method IN ('upfront', 'monthly', 'quarterly', 'milestone', 'over_time')),
  created_at timestamp DEFAULT now()
);

CREATE TABLE IF NOT EXISTS import_revenue_schedule (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id),
  obligation_id uuid NOT NULL REFERENCES import_revenue_performance_obligation(id),
  recognition_date date NOT NULL,
  amount numeric NOT NULL,
  gl_account_id uuid REFERENCES gl_accounts(id),
  status text DEFAULT 'pending',
  created_at timestamp DEFAULT now()
);

CREATE TABLE IF NOT EXISTS import_revenue_posting (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id),
  schedule_id uuid NOT NULL REFERENCES import_revenue_schedule(id),
  gl_entry_id uuid REFERENCES gl_entries(id),
  debit_account uuid REFERENCES gl_accounts(id),
  credit_account uuid REFERENCES gl_accounts(id),
  amount numeric NOT NULL,
  posted_at timestamp DEFAULT now(),
  created_at timestamp DEFAULT now()
);

CREATE TABLE IF NOT EXISTS import_revenue_milestone (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id),
  contract_id uuid NOT NULL REFERENCES import_revenue_contract(id),
  milestone_name text NOT NULL,
  target_date date,
  actual_completion_date date,
  revenue_trigger_amount numeric,
  status text DEFAULT 'pending'
);

ALTER TABLE import_revenue_contract ENABLE ROW LEVEL SECURITY;
ALTER TABLE import_revenue_performance_obligation ENABLE ROW LEVEL SECURITY;
ALTER TABLE import_revenue_schedule ENABLE ROW LEVEL SECURITY;
ALTER TABLE import_revenue_posting ENABLE ROW LEVEL SECURITY;
ALTER TABLE import_revenue_milestone ENABLE ROW LEVEL SECURITY;

CREATE POLICY "tenant_isolation" ON import_revenue_contract FOR ALL USING (tenant_id = current_tenant_id());
CREATE POLICY "tenant_isolation" ON import_revenue_performance_obligation FOR ALL USING (tenant_id = current_tenant_id());
CREATE POLICY "tenant_isolation" ON import_revenue_schedule FOR ALL USING (tenant_id = current_tenant_id());
CREATE POLICY "tenant_isolation" ON import_revenue_posting FOR ALL USING (tenant_id = current_tenant_id());
CREATE POLICY "tenant_isolation" ON import_revenue_milestone FOR ALL USING (tenant_id = current_tenant_id());

CREATE INDEX idx_import_revenue_contract_tenant ON import_revenue_contract(tenant_id);
CREATE INDEX idx_import_revenue_schedule_date ON import_revenue_schedule(recognition_date);
CREATE INDEX idx_import_revenue_posting_gl ON import_revenue_posting(debit_account, credit_account);
