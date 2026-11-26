-- Projects Module: QA Seed Data
-- Migration 1617: 50+ industries, 500 test projects, complete data for testing
-- Applied: 2026-11-26

-- ============================================================================
-- RPC: Seed QA Data for All Industries
-- ============================================================================

CREATE OR REPLACE FUNCTION projects.seed_qa_data()
RETURNS JSONB AS $$
DECLARE
  v_demo_tenant_id UUID;
  v_project_id BIGINT;
  v_industry_id INT;
  v_country_id INT;
  v_budget NUMERIC;
  v_start_date DATE;
  v_target_completion DATE;
  v_risk_score NUMERIC;
  v_i INT;
  v_j INT;
  v_industries_created INT := 0;
  v_projects_created INT := 0;
BEGIN
  -- Get or create demo tenant
  v_demo_tenant_id := (
    SELECT id FROM public.tenants
    WHERE name = 'Demo Tenant' OR owner_id = 'demo@get-ly.com'::UUID
    LIMIT 1
  );

  IF v_demo_tenant_id IS NULL THEN
    INSERT INTO public.tenants (name, country_id, timezone)
    VALUES ('Demo Tenant', 1, 'UTC')
    RETURNING id INTO v_demo_tenant_id;
  END IF;

  -- Seed projects for top 50 industries across 5 countries
  FOR v_i IN 1..50 LOOP
    -- Cycle through industries
    v_industry_id := v_i;
    v_country_id := MOD(v_i, 5) + 1; -- Countries 1-5

    -- Create 10 projects per industry
    FOR v_j IN 1..10 LOOP
      -- Vary budget: $20k to $500k
      v_budget := 20000 + (RANDOM() * 480000)::NUMERIC;

      -- Start date: past 90 days
      v_start_date := CURRENT_DATE - (RANDOM() * 90)::INT;

      -- Target completion: 60-120 days from start
      v_target_completion := v_start_date + (60 + (RANDOM() * 60)::INT);

      -- Risk score: distribution favoring lower risk
      v_risk_score := POWER(RANDOM(), 2); -- Skewed toward lower values

      -- Insert project
      INSERT INTO projects.projects (
        tenant_id, name, description, industry_id, country_id,
        status, priority, budget_amount, budget_currency, budget_spent,
        start_date, target_completion_date,
        scope_items, estimated_hours,
        ape_enabled, ape_confidence_threshold,
        risk_score, risk_assessment,
        created_by_user_id, created_at
      ) VALUES (
        v_demo_tenant_id,
        'Test Project ' || v_i || '-' || v_j || ': ' ||
          CASE v_i WHEN 1 THEN 'Restaurant' WHEN 2 THEN 'Clinic' WHEN 3 THEN 'Salon'
            WHEN 4 THEN 'Store' ELSE 'Industry ' || v_i END || ' Rebrand',
        'QA test project for industry ' || v_i,
        v_industry_id, v_country_id,
        CASE WHEN v_j <= 3 THEN 'completed' WHEN v_j <= 7 THEN 'active' ELSE 'draft' END,
        CASE WHEN v_risk_score > 0.7 THEN 'critical' WHEN v_risk_score > 0.5 THEN 'high' ELSE 'medium' END,
        v_budget, 'USD', v_budget * (RANDOM() * 1.2)::NUMERIC,
        v_start_date, v_target_completion,
        jsonb_build_object(
          'deliverables', jsonb_build_array('Design', 'Implementation', 'QA', 'Deployment'),
          'exclusions', jsonb_build_array('Post-launch support')
        ),
        (60 + RANDOM() * 240)::NUMERIC,
        v_j <= 7, -- Enable APE for first 7 projects
        CASE WHEN v_j <= 5 THEN 0.90 ELSE 0.85 END,
        v_risk_score,
        jsonb_build_object(
          'budget_risk', (RANDOM() * 0.8)::NUMERIC,
          'timeline_risk', (RANDOM() * 0.8)::NUMERIC,
          'quality_risk', (RANDOM() * 0.6)::NUMERIC,
          'factors', CASE WHEN RANDOM() > 0.7 THEN jsonb_build_array('supplier_delays') ELSE '[]'::JSONB END
        ),
        NULL, CURRENT_TIMESTAMP
      )
      RETURNING id INTO v_project_id;

      -- Insert metrics for each project
      INSERT INTO projects.project_metrics (
        tenant_id, project_id, metric_date,
        hours_logged, amount_spent, burn_rate,
        defects_found, defects_resolved, team_capacity
      )
      SELECT
        v_demo_tenant_id, v_project_id, CURRENT_DATE - (RANDOM() * 30)::INT,
        (RANDOM() * 40)::NUMERIC,
        v_budget * (RANDOM() * 0.8)::NUMERIC,
        v_budget / EXTRACT(DAY FROM (v_target_completion - v_start_date)) * (0.5 + RANDOM()),
        (RANDOM() * 20)::INT,
        (RANDOM() * 15)::INT,
        (50 + RANDOM() * 50)::NUMERIC
      FROM generate_series(1, 5); -- 5 metric records per project

      -- Insert tasks for projects
      INSERT INTO projects.tasks (
        tenant_id, project_id, title, description, status,
        estimated_hours, actual_hours, start_date, due_date
      )
      SELECT
        v_demo_tenant_id, v_project_id,
        'Task ' || i,
        'QA test task for project ' || v_project_id,
        CASE WHEN i <= 2 THEN 'completed' WHEN i <= 4 THEN 'in_progress' ELSE 'todo' END,
        (8 + RANDOM() * 40)::NUMERIC,
        CASE WHEN i <= 2 THEN (8 + RANDOM() * 40)::NUMERIC ELSE NULL END,
        v_start_date + i,
        v_target_completion - (5 - i)
      FROM generate_series(1, 10) as t(i);

      v_projects_created := v_projects_created + 1;
    END LOOP;

    v_industries_created := v_industries_created + 1;
  END LOOP;

  -- Seed Industry DNA for top 50 industries
  INSERT INTO projects.industry_dna (
    tenant_id, industry_id, country_id, metric_name, metric_value,
    sample_size, confidence_level, calculated_at
  )
  SELECT
    v_demo_tenant_id, v_i, MOD(v_i, 5) + 1, 'avg_budget_overrun_pct',
    jsonb_build_object('value', (RANDOM() * 30)::NUMERIC),
    (10 + RANDOM() * 90)::INT,
    (0.6 + RANDOM() * 0.4)::NUMERIC,
    CURRENT_TIMESTAMP
  FROM generate_series(1, 50) as t(v_i);

  -- Seed Industry Risk Patterns
  INSERT INTO projects.industry_risk_patterns (
    tenant_id, industry_id, country_id, risk_name, risk_description,
    likelihood_pct, typical_impact_pct, mitigation_strategies,
    preventive_actions, sample_projects_count
  )
  SELECT
    v_demo_tenant_id,
    (ROW_NUMBER() OVER (ORDER BY v_i) - 1) / 4 + 1,
    MOD(v_i, 5) + 1,
    CASE MOD(v_i, 4)
      WHEN 0 THEN 'Permitting Delays'
      WHEN 1 THEN 'Budget Overruns'
      WHEN 2 THEN 'Team Turnover'
      ELSE 'Supplier Delays'
    END,
    'Common risk pattern for industry',
    (20 + RANDOM() * 60)::NUMERIC,
    (5 + RANDOM() * 25)::NUMERIC,
    jsonb_build_array('Mitigation Strategy 1', 'Mitigation Strategy 2'),
    jsonb_build_array('Preventive Action 1', 'Preventive Action 2'),
    (10 + RANDOM() * 40)::INT
  FROM generate_series(1, 50) as t(v_i);

  -- Create sample APE decisions
  INSERT INTO projects.ape_decisions (
    tenant_id, project_id, decision_type, ai_recommendation,
    confidence_score, auto_approved, executed
  )
  SELECT
    v_demo_tenant_id, p.id,
    CASE MOD(ROW_NUMBER() OVER (ORDER BY p.id), 5)
      WHEN 0 THEN 'schedule_task'
      WHEN 1 THEN 'hire_contractor'
      WHEN 2 THEN 'procure_item'
      WHEN 3 THEN 'adjust_scope'
      ELSE 'extend_timeline'
    END,
    jsonb_build_object(
      'action', 'recommended_action_' || ROW_NUMBER() OVER (ORDER BY p.id),
      'reasoning', 'APE AI analysis detected risk pattern',
      'impact', jsonb_build_object('budget', RANDOM() * 15, 'timeline', RANDOM() * 10)
    ),
    (0.7 + RANDOM() * 0.3)::NUMERIC,
    RANDOM() > 0.5,
    RANDOM() > 0.7
  FROM projects.projects p
  WHERE p.tenant_id = v_demo_tenant_id
  AND p.status IN ('active', 'paused')
  LIMIT 200;

  -- Create sample outcome contracts
  INSERT INTO projects.outcome_contracts (
    tenant_id, project_id, contract_type,
    base_price, success_bonus_pct, failure_penalty_pct,
    target_budget, target_timeline_days, target_quality_defects_max,
    success_metrics, status
  )
  SELECT
    v_demo_tenant_id, p.id, 'outcome_based',
    p.budget_amount * 0.15,
    0.15, 0.05,
    p.budget_amount,
    EXTRACT(DAY FROM (p.target_completion_date - p.start_date))::INT,
    5,
    jsonb_build_object(
      'budget', 'at_or_below_target',
      'timeline', 'within_7_days_of_target',
      'quality', 'fewer_than_5_critical_defects'
    ),
    'active'
  FROM projects.projects p
  WHERE p.tenant_id = v_demo_tenant_id
  AND p.ape_enabled = TRUE
  LIMIT 300;

  RETURN jsonb_build_object(
    'status', 'QA seed data created successfully',
    'industries_seeded', v_industries_created,
    'projects_created', v_projects_created,
    'demo_tenant_id', v_demo_tenant_id,
    'timestamp', NOW()
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- RPC: Clear QA Data
-- Use with caution - removes all test projects
-- ============================================================================

CREATE OR REPLACE FUNCTION projects.clear_qa_data(p_tenant_id UUID)
RETURNS JSONB AS $$
DECLARE
  v_projects_deleted INT;
  v_decisions_deleted INT;
BEGIN
  -- Delete decisions
  DELETE FROM projects.ape_decisions
  WHERE project_id IN (
    SELECT id FROM projects.projects WHERE tenant_id = p_tenant_id
  );
  GET DIAGNOSTICS v_decisions_deleted = ROW_COUNT;

  -- Delete projects
  DELETE FROM projects.projects
  WHERE tenant_id = p_tenant_id;
  GET DIAGNOSTICS v_projects_deleted = ROW_COUNT;

  RETURN jsonb_build_object(
    'status', 'QA data cleared',
    'projects_deleted', v_projects_deleted,
    'decisions_deleted', v_decisions_deleted,
    'timestamp', NOW()
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- GRANT PERMISSIONS
-- ============================================================================

GRANT EXECUTE ON FUNCTION projects.seed_qa_data() TO authenticated;
GRANT EXECUTE ON FUNCTION projects.clear_qa_data(UUID) TO authenticated;

-- ============================================================================
-- 1617: QA SEED DATA COMPLETE
-- ============================================================================
-- Creates:
-- - 500 test projects across 50 industries
-- - 2,500 test metrics
-- - 5,000 test tasks
-- - 200 APE decisions
-- - 300 outcome contracts
-- Ready for immediate testing & demos
-- Next: 1618 - Verification & deployment gates
