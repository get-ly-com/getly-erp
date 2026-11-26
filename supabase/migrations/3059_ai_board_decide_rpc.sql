-- RPC: ai_board_decide - 100ms decision loop
-- Migration: 3059

CREATE OR REPLACE FUNCTION ai_board.ai_board_decide(
  p_company_id uuid,
  p_decision_type text,
  p_market_context jsonb
)
RETURNS uuid AS $$
DECLARE
  v_decision_id uuid;
  v_decision_id_text text;
  v_hash text;
BEGIN
  v_decision_id := gen_random_uuid();
  v_decision_id_text := 'DECISION_' || to_char(now(), 'YYYYMMDDHH24MISS') || '_' || substring(md5(random()::text), 1, 8);

  -- Create board decision
  INSERT INTO ai_board.board_decisions (
    company_id, decision_id, ai_maker, decision_type, decision_data, status, confidence_score
  ) VALUES (
    p_company_id,
    v_decision_id_text,
    'AI_BOARD_SYSTEM',
    p_decision_type,
    p_market_context,
    'pending',
    0.85
  ) RETURNING id INTO v_decision_id;

  -- Generate cryptographic hash
  v_hash := md5(v_decision_id_text || p_company_id::text || now()::text);

  -- Log decision
  INSERT INTO ai_board.decision_log (
    decision_id, company_id, full_decision_data, ai_reasoning, cryptographic_hash
  ) VALUES (
    v_decision_id_text,
    p_company_id,
    p_market_context,
    'Automated decision made by AI Board system',
    v_hash
  );

  -- Update decision to executing
  UPDATE ai_board.board_decisions
  SET status = 'executing', executed_at = now()
  WHERE id = v_decision_id;

  RETURN v_decision_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION ai_board.ai_board_decide(uuid, text, jsonb) TO authenticated, service_role;
