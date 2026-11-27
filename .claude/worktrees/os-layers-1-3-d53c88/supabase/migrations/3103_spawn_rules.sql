-- Spawn rules for new company creation
-- Migration: 3103

CREATE TABLE equity.spawn_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  parent_company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  spawn_config jsonb NOT NULL,
  when_to_spawn text NOT NULL,
  how_much_equity numeric(5,2) NOT NULL,
  success_metrics jsonb DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(parent_company_id)
);

CREATE INDEX idx_spawn_rules_parent ON equity.spawn_rules(parent_company_id);

-- Auto-update timestamp
CREATE OR REPLACE FUNCTION equity.update_spawn_rules_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER spawn_rules_update_timestamp
BEFORE UPDATE ON equity.spawn_rules
FOR EACH ROW
EXECUTE FUNCTION equity.update_spawn_rules_timestamp();

-- Enable RLS
ALTER TABLE equity.spawn_rules ENABLE ROW LEVEL SECURITY;

CREATE POLICY spawn_rules_via_company ON equity.spawn_rules
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = parent_company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY spawn_rules_service_role ON equity.spawn_rules
  FOR ALL USING (auth.role() = 'service_role');
