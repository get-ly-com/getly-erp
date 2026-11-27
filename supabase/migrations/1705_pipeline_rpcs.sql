-- Migration 1705: AI Deal Scoring & Pipeline RPCs
-- Applied: 2026-11-27

-- Score a deal using AI factors
CREATE OR REPLACE FUNCTION revenue_intelligence.score_deal(
  p_tenant UUID,
  p_opportunity_id UUID,
  p_engagement NUMERIC,
  p_budget NUMERIC,
  p_decision_maker NUMERIC,
  p_timeline NUMERIC,
  p_competitive NUMERIC
)
  RETURNS TABLE(
    score_id UUID,
    win_probability NUMERIC,
    next_action TEXT,
    risk_flags TEXT[]
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_overall_win NUMERIC;
  v_next_action TEXT;
  v_flags TEXT[] := ARRAY[]::TEXT[];
BEGIN
  v_overall_win := (p_engagement + p_budget + p_decision_maker + p_timeline + p_competitive) / 5;

  -- Determine next action
  v_next_action := CASE
    WHEN v_overall_win >= 0.8 THEN 'Close deal'
    WHEN v_overall_win >= 0.6 THEN 'Send proposal'
    WHEN v_overall_win >= 0.4 THEN 'Schedule demo'
    ELSE 'Qualify further'
  END;

  -- Identify risk flags
  IF p_engagement < 0.4 THEN v_flags := array_append(v_flags, 'Low engagement'); END IF;
  IF p_budget < 0.3 THEN v_flags := array_append(v_flags, 'Budget uncertain'); END IF;
  IF p_decision_maker < 0.5 THEN v_flags := array_append(v_flags, 'No clear decision maker'); END IF;
  IF p_timeline < 0.4 THEN v_flags := array_append(v_flags, 'Extended timeline'); END IF;
  IF p_competitive < 0.3 THEN v_flags := array_append(v_flags, 'Strong competitor'); END IF;

  INSERT INTO revenue_intelligence.deal_scores (
    tenant_id, opportunity_id, engagement_score, budget_confidence,
    decision_maker_score, timeline_confidence, competitive_position,
    next_action, risk_flags
  ) VALUES (
    p_tenant, p_opportunity_id, p_engagement, p_budget,
    p_decision_maker, p_timeline, p_competitive,
    v_next_action, v_flags
  )
  RETURNING id, overall_win_probability, next_action, risk_flags INTO v_score_id, v_overall_win, v_next_action, v_flags;

  RETURN QUERY SELECT v_score_id, v_overall_win, v_next_action, v_flags;
END;
$function$;

-- Get pipeline summary
CREATE OR REPLACE FUNCTION revenue_intelligence.get_pipeline_summary(p_tenant UUID)
  RETURNS TABLE(
    total_pipeline NUMERIC,
    stage_breakdown JSONB,
    weighted_forecast NUMERIC,
    avg_win_probability NUMERIC,
    deals_at_risk INT
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
  RETURN QUERY
  SELECT
    COALESCE(SUM(o.value), 0),
    jsonb_object_agg(o.stage, COUNT(*)),
    COALESCE(SUM(o.value * ds.overall_win_probability), 0),
    COALESCE(AVG(ds.overall_win_probability), 0),
    COUNT(CASE WHEN ds.overall_win_probability < 0.3 THEN 1 END)::INT
  FROM revenue_intelligence.opportunities o
  LEFT JOIN revenue_intelligence.deal_scores ds ON o.id = ds.opportunity_id
  WHERE o.tenant_id = p_tenant AND o.stage != 'closed_lost';
END;
$function$;

-- Auto-advance opportunities based on activity
CREATE OR REPLACE FUNCTION revenue_intelligence.auto_advance_pipeline(p_tenant UUID)
  RETURNS TABLE(
    opportunities_advanced INT,
    total_value_advanced NUMERIC
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
  WITH advancements AS (
    UPDATE revenue_intelligence.opportunities
    SET stage = CASE stage
      WHEN 'prospect' THEN 'qualified'
      WHEN 'qualified' THEN 'proposal'
      WHEN 'proposal' THEN 'negotiation'
      ELSE stage
    END,
    updated_at = NOW()
    WHERE tenant_id = p_tenant
      AND updated_at < NOW() - INTERVAL '7 days'
      AND stage NOT IN ('closed_won', 'closed_lost')
      AND EXISTS (
        SELECT 1 FROM revenue_intelligence.sales_activities
        WHERE opportunity_id = opportunities.id
          AND activity_date >= NOW() - INTERVAL '7 days'
      )
    RETURNING id, value
  )
  SELECT COUNT(*)::INT, COALESCE(SUM(value), 0)
  FROM advancements;
END;
$function$;

-- Grant execution rights
GRANT EXECUTE ON FUNCTION revenue_intelligence.score_deal(UUID, UUID, NUMERIC, NUMERIC, NUMERIC, NUMERIC, NUMERIC) TO authenticated;
GRANT EXECUTE ON FUNCTION revenue_intelligence.get_pipeline_summary(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION revenue_intelligence.auto_advance_pipeline(UUID) TO authenticated;
