-- Decision logging and audit trail
-- Migration: 3052

CREATE TABLE ai_board.decision_log (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  decision_id text NOT NULL,
  company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  full_decision_data jsonb DEFAULT '{}'::jsonb,
  ai_reasoning text,
  cryptographic_hash text NOT NULL UNIQUE,
  timestamp timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT fk_decision_log_decisions FOREIGN KEY (company_id, decision_id)
    REFERENCES ai_board.board_decisions(company_id, decision_id)
);

CREATE INDEX idx_decision_log_decision_id ON ai_board.decision_log(decision_id);
CREATE INDEX idx_decision_log_company ON ai_board.decision_log(company_id);
CREATE INDEX idx_decision_log_timestamp ON ai_board.decision_log(timestamp);
CREATE INDEX idx_decision_log_hash ON ai_board.decision_log(cryptographic_hash);
