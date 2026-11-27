-- Layer 2: Autonomous AI Board (Migrations 3051-3100)
-- AI-driven decision-making system
-- Migration: 3051

CREATE SCHEMA IF NOT EXISTS ai_board;

-- Board decisions table
CREATE TABLE ai_board.board_decisions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  decision_id text NOT NULL UNIQUE,
  ai_maker text NOT NULL,
  decision_type text NOT NULL,
  decision_data jsonb DEFAULT '{}'::jsonb,
  impact_financial numeric(15,2),
  impact_operational text,
  confidence_score numeric(3,2) CHECK (confidence_score >= 0 AND confidence_score <= 1),
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'executing', 'completed', 'failed', 'rolled_back')),
  created_at timestamptz NOT NULL DEFAULT now(),
  executed_at timestamptz,
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(company_id, decision_id)
);

CREATE INDEX idx_board_decisions_company ON ai_board.board_decisions(company_id);
CREATE INDEX idx_board_decisions_decision_id ON ai_board.board_decisions(decision_id);
CREATE INDEX idx_board_decisions_ai_maker ON ai_board.board_decisions(ai_maker);
CREATE INDEX idx_board_decisions_status ON ai_board.board_decisions(status);
CREATE INDEX idx_board_decisions_created ON ai_board.board_decisions(created_at);

-- Auto-update timestamp
CREATE OR REPLACE FUNCTION ai_board.update_board_decisions_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER board_decisions_update_timestamp
BEFORE UPDATE ON ai_board.board_decisions
FOR EACH ROW
EXECUTE FUNCTION ai_board.update_board_decisions_timestamp();
