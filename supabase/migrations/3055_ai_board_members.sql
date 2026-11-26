-- AI Board members and roles
-- Migration: 3055

CREATE TABLE ai_board.ai_board_members (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  role text NOT NULL,
  ai_model text NOT NULL,
  last_decision_at timestamptz,
  decision_count integer DEFAULT 0,
  accuracy_score numeric(3,2) DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(company_id, role)
);

CREATE INDEX idx_ai_board_members_company ON ai_board.ai_board_members(company_id);
CREATE INDEX idx_ai_board_members_role ON ai_board.ai_board_members(role);

-- Enable RLS
ALTER TABLE ai_board.ai_board_members ENABLE ROW LEVEL SECURITY;

CREATE POLICY ai_board_members_via_company ON ai_board.ai_board_members
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY ai_board_members_service_role ON ai_board.ai_board_members
  FOR ALL USING (auth.role() = 'service_role');
