-- Pillar 7 tables (1900-series)
CREATE TABLE import_pillar7_data (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  data jsonb NOT NULL,
  status text DEFAULT 'pending',
  created_at timestamp DEFAULT now(),
  updated_at timestamp DEFAULT now()
);

ALTER TABLE import_pillar7_data ENABLE ROW LEVEL SECURITY;
CREATE POLICY "tenant_isolation" ON import_pillar7_data FOR ALL USING (tenant_id = current_tenant_id());
CREATE INDEX idx_import_pillar7_tenant ON import_pillar7_data(tenant_id);
