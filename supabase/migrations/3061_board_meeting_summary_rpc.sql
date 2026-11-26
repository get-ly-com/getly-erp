-- RPC: board_meeting_summary - Summarize decisions in a period
-- Migration: 3061

CREATE OR REPLACE FUNCTION ai_board.board_meeting_summary(
  p_company_id uuid,
  p_period text
)
RETURNS jsonb AS $$
DECLARE
  v_start_date timestamptz;
  v_end_date timestamptz;
  v_summary jsonb;
  v_decisions jsonb;
BEGIN
  -- Parse period (e.g., 'month', 'week', 'quarter')
  CASE p_period
    WHEN 'week' THEN
      v_start_date := now() - INTERVAL '7 days';
      v_end_date := now();
    WHEN 'month' THEN
      v_start_date := now() - INTERVAL '30 days';
      v_end_date := now();
    WHEN 'quarter' THEN
      v_start_date := now() - INTERVAL '90 days';
      v_end_date := now();
    ELSE
      RAISE EXCEPTION 'Invalid period: %', p_period;
  END CASE;

  -- Get all decisions in period
  SELECT jsonb_agg(
    jsonb_build_object(
      'decision_id', decision_id,
      'ai_maker', ai_maker,
      'decision_type', decision_type,
      'status', status,
      'confidence_score', confidence_score,
      'financial_impact', impact_financial,
      'created_at', created_at
    )
  ) INTO v_decisions
  FROM ai_board.board_decisions
  WHERE company_id = p_company_id
    AND created_at >= v_start_date
    AND created_at <= v_end_date;

  v_summary := jsonb_build_object(
    'company_id', p_company_id,
    'period', p_period,
    'start_date', v_start_date,
    'end_date', v_end_date,
    'total_decisions', (SELECT COUNT(*) FROM ai_board.board_decisions
      WHERE company_id = p_company_id AND created_at >= v_start_date AND created_at <= v_end_date),
    'completed_decisions', (SELECT COUNT(*) FROM ai_board.board_decisions
      WHERE company_id = p_company_id AND status = 'completed' AND created_at >= v_start_date AND created_at <= v_end_date),
    'decisions', COALESCE(v_decisions, '[]'::jsonb)
  );

  RETURN v_summary;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION ai_board.board_meeting_summary(uuid, text) TO authenticated, service_role;
