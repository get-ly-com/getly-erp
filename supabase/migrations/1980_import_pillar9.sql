-- Migration 1980: Pillar 9 - IMPORT Godmode
CREATE TABLE IF NOT EXISTS import_pillar9_data (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  data jsonb NOT NULL,
  status text DEFAULT 'pending',
  created_at timestamp DEFAULT now()
);

ALTER TABLE import_pillar9_data ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_isolation ON import_pillar9_data FOR ALL USING (tenant_id = current_tenant_id());
