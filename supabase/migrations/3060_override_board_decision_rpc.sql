-- RPC: override_board_decision - Override one decision per week
-- Migration: 3060

CREATE OR REPLACE FUNCTION ai_board.override_board_decision(
  p_decision_id uuid,
  p_reason text,
  p_user_id uuid
)
RETURNS void AS $$
DECLARE
  v_override_id text;
  v_override_count integer;
BEGIN
  v_override_id := 'OVERRIDE_' || to_char(now(), 'YYYYMMDDHH24MISS');

  -- Check override limit (1 per week per company)
  SELECT COUNT(*) INTO v_override_count
  FROM ai_board.override_log
  WHERE company_id = (SELECT company_id FROM ai_board.board_decisions WHERE id = p_decision_id)
    AND created_at > now() - INTERVAL '7 days';

  IF v_override_count >= 1 THEN
    RAISE EXCEPTION 'Override limit reached: only 1 override per week allowed';
  END IF;

  -- Log override
  INSERT INTO ai_board.override_log (
    override_id, decision_id, company_id, overridden_by, reason
  )
  SELECT v_override_id, decision_id, company_id, p_user_id, p_reason
  FROM ai_board.board_decisions
  WHERE id = p_decision_id;

  -- Revert decision status
  UPDATE ai_board.board_decisions
  SET status = 'rolled_back'
  WHERE id = p_decision_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION ai_board.override_board_decision(uuid, text, uuid) TO authenticated, service_role;
