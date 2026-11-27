-- RLS policies for AI Board schema
-- Migration: 3058

ALTER TABLE ai_board.board_decisions ENABLE ROW LEVEL SECURITY;
ALTER TABLE ai_board.decision_log ENABLE ROW LEVEL SECURITY;
ALTER TABLE ai_board.override_log ENABLE ROW LEVEL SECURITY;
ALTER TABLE ai_board.policy_framework ENABLE ROW LEVEL SECURITY;

-- Board decisions access
CREATE POLICY board_decisions_via_company ON ai_board.board_decisions
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY board_decisions_service_role ON ai_board.board_decisions
  FOR ALL USING (auth.role() = 'service_role');

-- Decision log access
CREATE POLICY decision_log_via_company ON ai_board.decision_log
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY decision_log_service_role ON ai_board.decision_log
  FOR ALL USING (auth.role() = 'service_role');

-- Override log access
CREATE POLICY override_log_via_company ON ai_board.override_log
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY override_log_service_role ON ai_board.override_log
  FOR ALL USING (auth.role() = 'service_role');

-- Policy framework access
CREATE POLICY policy_framework_via_company ON ai_board.policy_framework
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY policy_framework_service_role ON ai_board.policy_framework
  FOR ALL USING (auth.role() = 'service_role');
