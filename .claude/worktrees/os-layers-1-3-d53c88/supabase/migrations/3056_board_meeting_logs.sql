-- Board meeting logs
-- Migration: 3056

CREATE TABLE ai_board.board_meeting_logs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  meeting_id text NOT NULL UNIQUE,
  company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  meeting_timestamp timestamptz NOT NULL DEFAULT now(),
  decisions_made integer DEFAULT 0,
  all_decisions jsonb DEFAULT '[]'::jsonb,
  duration_ms integer DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_board_meeting_logs_company ON ai_board.board_meeting_logs(company_id);
CREATE INDEX idx_board_meeting_logs_meeting_id ON ai_board.board_meeting_logs(meeting_id);
CREATE INDEX idx_board_meeting_logs_timestamp ON ai_board.board_meeting_logs(meeting_timestamp);

-- Enable RLS
ALTER TABLE ai_board.board_meeting_logs ENABLE ROW LEVEL SECURITY;

CREATE POLICY board_meeting_logs_via_company ON ai_board.board_meeting_logs
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY board_meeting_logs_service_role ON ai_board.board_meeting_logs
  FOR ALL USING (auth.role() = 'service_role');
