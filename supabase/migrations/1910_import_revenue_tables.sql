-- Pillar 2: Revenue Recognition Engine
CREATE TABLE import_revenue_contract (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  customer_id uuid REFERENCES customers(id),
  contract_text text NOT NULL,
  parsed_terms jsonb NOT NULL,
  country text NOT NULL,
  industry text NOT NULL,
  created_at timestamp DEFAULT now()
);

CREATE TABLE import_revenue_performance_obligation (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  contract_id uuid REFERENCES import_revenue_contract(id),
  description text NOT NULL,
  amount numeric NOT NULL,
  recognition_method text, -- 'upfront', 'monthly', 'milestone'
  created_at timestamp DEFAULT now()
);

CREATE TABLE import_revenue_schedule (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  obligation_id uuid REFERENCES import_revenue_performance_obligation(id),
  recognition_date date NOT NULL,
  amount numeric NOT NULL,
  created_at timestamp DEFAULT now()
);

CREATE TABLE import_revenue_posting (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  schedule_id uuid REFERENCES import_revenue_schedule(id),
  gl_entry_id uuid REFERENCES gl_entries(id),
  posted_at timestamp DEFAULT now(),
  created_at timestamp DEFAULT now()
);

CREATE TABLE import_revenue_audit (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  contract_id uuid REFERENCES import_revenue_contract(id),
  asc_606_compliance boolean,
  audit_notes jsonb,
  created_at timestamp DEFAULT now()
);

CREATE INDEX idx_import_revenue_contract_tenant ON import_revenue_contract(tenant_id);
CREATE INDEX idx_import_revenue_posting_tenant ON import_revenue_posting(tenant_id);

ALTER TABLE import_revenue_contract ENABLE ROW LEVEL SECURITY;
ALTER TABLE import_revenue_performance_obligation ENABLE ROW LEVEL SECURITY;
ALTER TABLE import_revenue_schedule ENABLE ROW LEVEL SECURITY;
ALTER TABLE import_revenue_posting ENABLE ROW LEVEL SECURITY;
ALTER TABLE import_revenue_audit ENABLE ROW LEVEL SECURITY;

CREATE POLICY "tenant_isolation" ON import_revenue_contract FOR ALL USING (tenant_id = current_tenant_id());
CREATE POLICY "tenant_isolation" ON import_revenue_performance_obligation FOR ALL USING (tenant_id = current_tenant_id());
CREATE POLICY "tenant_isolation" ON import_revenue_schedule FOR ALL USING (tenant_id = current_tenant_id());
CREATE POLICY "tenant_isolation" ON import_revenue_posting FOR ALL USING (tenant_id = current_tenant_id());
CREATE POLICY "tenant_isolation" ON import_revenue_audit FOR ALL USING (tenant_id = current_tenant_id());
