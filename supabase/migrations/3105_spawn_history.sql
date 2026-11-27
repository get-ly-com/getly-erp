-- Spawn history tracking
-- Migration: 3105

CREATE TABLE equity.spawn_history (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  parent_company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  child_company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  spawn_date timestamptz NOT NULL DEFAULT now(),
  parent_equity_granted numeric(5,2) NOT NULL,
  rationale text,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(parent_company_id, child_company_id)
);

CREATE INDEX idx_spawn_history_parent ON equity.spawn_history(parent_company_id);
CREATE INDEX idx_spawn_history_child ON equity.spawn_history(child_company_id);
CREATE INDEX idx_spawn_history_date ON equity.spawn_history(spawn_date);

-- Enable RLS
ALTER TABLE equity.spawn_history ENABLE ROW LEVEL SECURITY;

CREATE POLICY spawn_history_via_parent ON equity.spawn_history
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = parent_company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY spawn_history_service_role ON equity.spawn_history
  FOR ALL USING (auth.role() = 'service_role');
