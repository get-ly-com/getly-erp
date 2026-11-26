-- Override log for board decisions
-- Migration: 3053

CREATE TABLE ai_board.override_log (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  override_id text NOT NULL UNIQUE,
  decision_id text NOT NULL,
  company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  overridden_by uuid NOT NULL REFERENCES auth.users(id),
  reason text NOT NULL,
  reversed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT fk_override_log_decisions FOREIGN KEY (company_id, decision_id)
    REFERENCES ai_board.board_decisions(company_id, decision_id)
);

CREATE INDEX idx_override_log_decision_id ON ai_board.override_log(decision_id);
CREATE INDEX idx_override_log_company ON ai_board.override_log(company_id);
CREATE INDEX idx_override_log_created ON ai_board.override_log(created_at);
