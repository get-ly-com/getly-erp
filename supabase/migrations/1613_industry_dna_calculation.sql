-- Industry DNA Calculation & ML Scoring Engine
-- Migration 1613: Benchmark metrics, risk pattern detection, confidence scoring
-- Applied: 2026-11-26

-- ============================================================================
-- RPC: Calculate Industry DNA Metrics
-- Aggregates completed projects to build intelligence for each industry/country
-- ============================================================================

CREATE OR REPLACE FUNCTION projects.calculate_industry_dna(
  p_industry_id INTEGER,
  p_country_id INTEGER
)
RETURNS JSONB AS $$
DECLARE
  v_completed_projects INT;
  v_avg_budget NUMERIC;
  v_avg_duration INT;
  v_avg_budget_overrun_pct NUMERIC;
  v_avg_timeline_overrun_pct NUMERIC;
  v_budget_overrun_rate_pct NUMERIC;
  v_timeline_miss_rate_pct NUMERIC;
  v_common_risks TEXT[];
BEGIN
  -- Count completed projects for this industry/country
  SELECT COUNT(*) INTO v_completed_projects
  FROM projects.projects
  WHERE industry_id = p_industry_id
  AND country_id = p_country_id
  AND status = 'completed';

  -- If less than 3 projects, insufficient data
  IF v_completed_projects < 3 THEN
    RETURN jsonb_build_object(
      'error', 'Insufficient data',
      'completed_projects', v_completed_projects,
      'min_required', 3
    );
  END IF;

  -- Calculate average metrics
  SELECT
    AVG(budget_amount),
    AVG(EXTRACT(DAY FROM (actual_completion_date - start_date)))::INT,
    AVG(GREATEST(0, ((budget_spent - budget_amount) / budget_amount) * 100))::NUMERIC,
    AVG(GREATEST(0, (EXTRACT(DAY FROM (actual_completion_date - target_completion_date)) /
      EXTRACT(DAY FROM (target_completion_date - start_date))) * 100))::NUMERIC,
    COUNT(*) FILTER (WHERE budget_spent > budget_amount)::NUMERIC / v_completed_projects * 100,
    COUNT(*) FILTER (WHERE actual_completion_date > target_completion_date)::NUMERIC / v_completed_projects * 100
  INTO v_avg_budget, v_avg_duration, v_avg_budget_overrun_pct, v_avg_timeline_overrun_pct,
    v_budget_overrun_rate_pct, v_timeline_miss_rate_pct
  FROM projects.projects
  WHERE industry_id = p_industry_id
  AND country_id = p_country_id
  AND status = 'completed'
  AND actual_completion_date IS NOT NULL;

  -- Identify common risk patterns
  SELECT ARRAY_AGG(DISTINCT risk_name) INTO v_common_risks
  FROM projects.industry_risk_patterns
  WHERE industry_id = p_industry_id
  AND country_id = p_country_id
  AND likelihood_pct > 30;

  -- Update or insert industry DNA records
  INSERT INTO projects.industry_dna (tenant_id, industry_id, country_id, metric_name, metric_value, sample_size, confidence_level)
  VALUES
    (NULL, p_industry_id, p_country_id, 'avg_budget',
     jsonb_build_object('value', v_avg_budget, 'currency', 'USD'),
     v_completed_projects, LEAST(1.0, (v_completed_projects::NUMERIC / 50))),

    (NULL, p_industry_id, p_country_id, 'avg_duration_days',
     jsonb_build_object('value', v_avg_duration),
     v_completed_projects, LEAST(1.0, (v_completed_projects::NUMERIC / 50))),

    (NULL, p_industry_id, p_country_id, 'avg_budget_overrun_pct',
     jsonb_build_object('value', ROUND(v_avg_budget_overrun_pct, 2)),
     v_completed_projects, LEAST(1.0, (v_completed_projects::NUMERIC / 50))),

    (NULL, p_industry_id, p_country_id, 'avg_timeline_overrun_pct',
     jsonb_build_object('value', ROUND(v_avg_timeline_overrun_pct, 2)),
     v_completed_projects, LEAST(1.0, (v_completed_projects::NUMERIC / 50))),

    (NULL, p_industry_id, p_country_id, 'budget_overrun_rate',
     jsonb_build_object('value', ROUND(v_budget_overrun_rate_pct, 2), 'unit', 'percent_of_projects'),
     v_completed_projects, LEAST(1.0, (v_completed_projects::NUMERIC / 50))),

    (NULL, p_industry_id, p_country_id, 'timeline_miss_rate',
     jsonb_build_object('value', ROUND(v_timeline_miss_rate_pct, 2), 'unit', 'percent_of_projects'),
     v_completed_projects, LEAST(1.0, (v_completed_projects::NUMERIC / 50))),

    (NULL, p_industry_id, p_country_id, 'common_risks',
     jsonb_build_object('risks', v_common_risks),
     v_completed_projects, 0.5)
  ON CONFLICT (tenant_id, industry_id, country_id, metric_name)
  DO UPDATE SET
    metric_value = EXCLUDED.metric_value,
    sample_size = EXCLUDED.sample_size,
    confidence_level = EXCLUDED.confidence_level,
    updated_at = NOW();

  RETURN jsonb_build_object(
    'industry_id', p_industry_id,
    'country_id', p_country_id,
    'completed_projects_analyzed', v_completed_projects,
    'metrics', jsonb_build_object(
      'avg_budget', v_avg_budget,
      'avg_duration_days', v_avg_duration,
      'avg_budget_overrun_pct', ROUND(v_avg_budget_overrun_pct, 2),
      'avg_timeline_overrun_pct', ROUND(v_avg_timeline_overrun_pct, 2),
      'budget_overrun_rate_pct', ROUND(v_budget_overrun_rate_pct, 2),
      'timeline_miss_rate_pct', ROUND(v_timeline_miss_rate_pct, 2),
      'common_risks', v_common_risks
    ),
    'confidence', LEAST(1.0, (v_completed_projects::NUMERIC / 50)),
    'calculated_at', NOW()
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: Identify Risk Patterns in Industry
-- Detects recurring problems in historical projects
-- ============================================================================

CREATE OR REPLACE FUNCTION projects.identify_industry_risk_patterns(
  p_industry_id INTEGER,
  p_country_id INTEGER
)
RETURNS JSONB AS $$
DECLARE
  v_risk_patterns RECORD;
  v_patterns JSONB;
  v_permitting_risk_count INT;
  v_budget_risk_count INT;
  v_team_risk_count INT;
  v_supplier_risk_count INT;
  v_total_projects INT;
BEGIN
  -- Get total completed projects for baseline
  SELECT COUNT(*) INTO v_total_projects
  FROM projects.projects
  WHERE industry_id = p_industry_id
  AND country_id = p_country_id
  AND status = 'completed';

  IF v_total_projects < 5 THEN
    RETURN jsonb_build_object('error', 'Insufficient historical data');
  END IF;

  -- Count specific risk occurrences
  v_permitting_risk_count := COALESCE((
    SELECT COUNT(*) FROM projects.projects
    WHERE industry_id = p_industry_id
    AND country_id = p_country_id
    AND status = 'completed'
    AND risk_assessment @> '{"factors": "permitting"}'::JSONB
  ), 0);

  v_budget_risk_count := COALESCE((
    SELECT COUNT(*) FROM projects.projects
    WHERE industry_id = p_industry_id
    AND country_id = p_country_id
    AND status = 'completed'
    AND budget_spent > budget_amount * 1.1
  ), 0);

  v_team_risk_count := COALESCE((
    SELECT COUNT(*) FROM projects.projects
    WHERE industry_id = p_industry_id
    AND country_id = p_country_id
    AND status = 'completed'
    AND risk_assessment @> '{"factors": "team_turnover"}'::JSONB
  ), 0);

  v_supplier_risk_count := COALESCE((
    SELECT COUNT(*) FROM projects.projects
    WHERE industry_id = p_industry_id
    AND country_id = p_country_id
    AND status = 'completed'
    AND risk_assessment @> '{"factors": "supplier_delays"}'::JSONB
  ), 0);

  -- Insert identified risk patterns
  INSERT INTO projects.industry_risk_patterns (
    tenant_id, industry_id, country_id, risk_name, risk_description,
    likelihood_pct, typical_impact_pct, mitigation_strategies,
    preventive_actions, sample_projects_count
  ) VALUES
    (NULL, p_industry_id, p_country_id, 'Permitting Delays',
     'Regulatory approval takes longer than estimated',
     ROUND((v_permitting_risk_count::NUMERIC / v_total_projects) * 100, 1),
     15, -- typical 15% budget impact
     jsonb_build_array(
       'Hire local permitting consultant',
       'Build 20% buffer into timeline',
       'Pre-file applications in parallel'
     ),
     jsonb_build_array(
       'Begin permitting process 2 weeks before project start',
       'Identify all required approvals upfront',
       'Create compliance checklist'
     ),
     v_permitting_risk_count),

    (NULL, p_industry_id, p_country_id, 'Budget Overruns',
     'Projects exceed budget by 10%+ due to scope creep or unexpected costs',
     ROUND((v_budget_risk_count::NUMERIC / v_total_projects) * 100, 1),
     12,
     jsonb_build_array(
       'Implement strict change control process',
       'Reserve 10% contingency fund',
       'Weekly budget reviews'
     ),
     jsonb_build_array(
       'Lock scope in writing at kickoff',
       'Price everything with 15% buffer',
       'Require approval for any expense > $5k'
     ),
     v_budget_risk_count),

    (NULL, p_industry_id, p_country_id, 'Team Turnover',
     'Key team members leave mid-project',
     ROUND((v_team_risk_count::NUMERIC / v_total_projects) * 100, 1),
     20,
     jsonb_build_array(
       'Cross-train backup team members',
       'Document decisions & progress daily',
       'Monthly retention bonuses'
     ),
     jsonb_build_array(
       'Hire teams before project start',
       'Create knowledge base during planning',
       'Build 2-week onboarding into timeline'
     ),
     v_team_risk_count),

    (NULL, p_industry_id, p_country_id, 'Supplier Delays',
     'Third-party vendors miss delivery dates',
     ROUND((v_supplier_risk_count::NUMERIC / v_total_projects) * 100, 1),
     25,
     jsonb_build_array(
       'Diversify supplier base',
       'Build 3-week buffer into orders',
       'Weekly supplier status calls'
     ),
     jsonb_build_array(
       'Pre-qualify suppliers 4 weeks prior',
       'Order critical items first',
       'Set SLAs with penalties'
     ),
     v_supplier_risk_count)
  ON CONFLICT (industry_id, country_id, risk_name)
  DO UPDATE SET
    likelihood_pct = EXCLUDED.likelihood_pct,
    sample_projects_count = EXCLUDED.sample_projects_count,
    last_occurred_date = CURRENT_DATE;

  RETURN jsonb_build_object(
    'industry_id', p_industry_id,
    'country_id', p_country_id,
    'patterns_identified', 4,
    'patterns', jsonb_build_object(
      'permitting_risk_pct', ROUND((v_permitting_risk_count::NUMERIC / v_total_projects) * 100, 1),
      'budget_overrun_risk_pct', ROUND((v_budget_risk_count::NUMERIC / v_total_projects) * 100, 1),
      'team_turnover_risk_pct', ROUND((v_team_risk_count::NUMERIC / v_total_projects) * 100, 1),
      'supplier_delay_risk_pct', ROUND((v_supplier_risk_count::NUMERIC / v_total_projects) * 100, 1)
    )
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: Update Project Benchmarks
-- Creates benchmark record comparing project to industry peers
-- ============================================================================

CREATE OR REPLACE FUNCTION projects.update_project_benchmark(
  p_tenant_id UUID,
  p_project_id BIGINT
)
RETURNS JSONB AS $$
DECLARE
  v_project RECORD;
  v_industry_avg RECORD;
  v_benchmark RECORD;
BEGIN
  SELECT * INTO v_project FROM projects.projects
  WHERE id = p_project_id AND tenant_id = p_tenant_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('error', 'Project not found');
  END IF;

  -- Get industry DNA for this combination
  SELECT
    (metric_value ->> 'value')::NUMERIC as avg_budget,
    EXTRACT(DAY FROM INTERVAL '1 day' * (metric_value ->> 'value')::INT)::INT as avg_duration_days
  INTO v_industry_avg
  FROM projects.industry_dna
  WHERE industry_id = v_project.industry_id
  AND country_id = v_project.country_id
  AND metric_name IN ('avg_budget', 'avg_duration_days')
  LIMIT 1;

  -- Insert or update benchmark
  INSERT INTO projects.project_benchmarks (
    tenant_id, project_id,
    industry_avg_budget,
    industry_avg_timeline_days,
    budget_vs_industry_pct,
    timeline_vs_industry_pct,
    budget_efficiency_percentile
  ) VALUES (
    p_tenant_id, p_project_id,
    COALESCE(v_industry_avg.avg_budget, 50000),
    COALESCE(v_industry_avg.avg_duration_days, 60),
    ROUND(((v_project.budget_amount - COALESCE(v_industry_avg.avg_budget, 50000)) /
      COALESCE(v_industry_avg.avg_budget, 50000) * 100)::NUMERIC, 2),
    ROUND((EXTRACT(DAY FROM (v_project.target_completion_date - v_project.start_date)) -
      COALESCE(v_industry_avg.avg_duration_days, 60)) /
      COALESCE(v_industry_avg.avg_duration_days, 60) * 100, 2),
    CASE
      WHEN v_project.budget_amount < COALESCE(v_industry_avg.avg_budget, 50000) * 0.8 THEN 95
      WHEN v_project.budget_amount < COALESCE(v_industry_avg.avg_budget, 50000) THEN 70
      ELSE 40
    END
  )
  ON CONFLICT (tenant_id, project_id)
  DO UPDATE SET
    calculated_at = NOW();

  RETURN jsonb_build_object(
    'benchmark_updated', TRUE,
    'industry_avg_budget', COALESCE(v_industry_avg.avg_budget, 50000),
    'this_project_budget', v_project.budget_amount,
    'vs_industry', ROUND(((v_project.budget_amount - COALESCE(v_industry_avg.avg_budget, 50000)) /
      COALESCE(v_industry_avg.avg_budget, 50000) * 100)::NUMERIC, 2)
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: Calculate ML-Based Confidence Scoring
-- Scores recommendation confidence based on data quality & sample size
-- ============================================================================

CREATE OR REPLACE FUNCTION projects.calculate_confidence_score(
  p_industry_id INTEGER,
  p_country_id INTEGER,
  p_sample_size INT,
  p_data_age_days INT
)
RETURNS NUMERIC AS $$
DECLARE
  v_base_confidence NUMERIC := 0.5;
  v_sample_boost NUMERIC;
  v_freshness_boost NUMERIC;
BEGIN
  -- Confidence increases with sample size (diminishing returns)
  v_sample_boost := LEAST(0.35, (p_sample_size::NUMERIC / 100) * 0.35);

  -- Freshness boost: data less than 90 days old gets higher confidence
  IF p_data_age_days < 90 THEN
    v_freshness_boost := 0.1;
  ELSIF p_data_age_days < 180 THEN
    v_freshness_boost := 0.05;
  ELSE
    v_freshness_boost := 0;
  END IF;

  RETURN LEAST(1.0, v_base_confidence + v_sample_boost + v_freshness_boost);
END;
$$ LANGUAGE plpgsql IMMUTABLE;

-- ============================================================================
-- RPC: Batch Calculate All Industry DNA
-- Runs periodically to update all industry/country combinations
-- ============================================================================

CREATE OR REPLACE FUNCTION projects.batch_calculate_industry_dna()
RETURNS TABLE(
  industry_id INT,
  country_id INT,
  status TEXT,
  result JSONB
) AS $$
DECLARE
  v_industry_id INT;
  v_country_id INT;
  v_cursor CURSOR FOR
    SELECT DISTINCT industry_id, country_id
    FROM projects.projects
    WHERE status = 'completed'
    AND industry_id IS NOT NULL
    AND country_id IS NOT NULL;
BEGIN
  OPEN v_cursor;
  LOOP
    FETCH v_cursor INTO v_industry_id, v_country_id;
    EXIT WHEN NOT FOUND;

    RETURN QUERY SELECT
      v_industry_id,
      v_country_id,
      'processed',
      projects.calculate_industry_dna(v_industry_id, v_country_id);
  END LOOP;
  CLOSE v_cursor;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- GRANT PERMISSIONS
-- ============================================================================

GRANT EXECUTE ON FUNCTION projects.calculate_industry_dna(INT, INT) TO authenticated;
GRANT EXECUTE ON FUNCTION projects.identify_industry_risk_patterns(INT, INT) TO authenticated;
GRANT EXECUTE ON FUNCTION projects.update_project_benchmark(UUID, BIGINT) TO authenticated;
GRANT EXECUTE ON FUNCTION projects.calculate_confidence_score(INT, INT, INT, INT) TO authenticated;
GRANT EXECUTE ON FUNCTION projects.batch_calculate_industry_dna() TO authenticated;

-- ============================================================================
-- 1613: INDUSTRY DNA COMPLETE
-- ============================================================================
-- Functions provide:
-- - Historical metric calculation & aggregation
-- - Risk pattern detection
-- - Project benchmark creation
-- - ML-based confidence scoring
-- - Batch processing for all industries
-- Next: 1614 - Outcome pricing & orchestration
