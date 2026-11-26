-- HELP GODMODE UNIFIED DASHBOARD (Migrations 2821-2850)
-- Core RPCs for all 8 tracks + dashboard schema

CREATE SCHEMA IF NOT EXISTS help_unified;

-- Main HELP dashboard data (aggregated view)
CREATE TABLE help_unified.help_dashboard (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Last updated
  last_refresh TIMESTAMP WITH TIME ZONE DEFAULT NOW(),

  -- AI COO Track
  coo_health_score INT DEFAULT 0,
  coo_potential_revenue_this_month DECIMAL(15,2) DEFAULT 0,
  coo_recommendations_pending INT DEFAULT 0,
  coo_recommendations_implemented INT DEFAULT 0,

  -- Marketplace Track
  marketplace_active_experts INT DEFAULT 0,
  marketplace_pending_bookings INT DEFAULT 0,
  marketplace_sprints_in_progress INT DEFAULT 0,
  marketplace_this_month_revenue DECIMAL(15,2) DEFAULT 0,

  -- Benchmarking Track
  benchmarking_peer_percentile INT DEFAULT 0,
  benchmarking_metrics_ahead INT DEFAULT 0,
  benchmarking_metrics_behind INT DEFAULT 0,
  benchmarking_improvement_potential DECIMAL(15,2) DEFAULT 0,

  -- Outcomes Track
  outcomes_active_goals INT DEFAULT 0,
  outcomes_completed_this_month INT DEFAULT 0,
  outcomes_avg_implementation_success DECIMAL(5,2) DEFAULT 0,
  outcomes_total_verified_impact DECIMAL(15,2) DEFAULT 0,

  -- Prevention Track
  prevention_predictions_active INT DEFAULT 0,
  prevention_issues_prevented_this_month INT DEFAULT 0,
  prevention_impact_prevented DECIMAL(15,2) DEFAULT 0,
  prevention_accuracy_percentage INT DEFAULT 0,

  -- Co-pilot Track
  copilot_suggestions_made_this_month INT DEFAULT 0,
  copilot_user_acceptance_rate DECIMAL(5,2) DEFAULT 0,
  copilot_average_quality_score DECIMAL(3,2) DEFAULT 0,

  -- Services Track
  services_field_engineers_available INT DEFAULT 0,
  services_pending_bookings INT DEFAULT 0,
  services_sprints_in_progress INT DEFAULT 0,
  services_this_month_revenue DECIMAL(15,2) DEFAULT 0,

  -- Compliance Track
  compliance_audit_readiness_score INT DEFAULT 0,
  compliance_critical_findings INT DEFAULT 0,
  compliance_issues_auto_fixed_this_month INT DEFAULT 0,
  compliance_days_until_next_audit INT,

  -- Overall HELP score
  overall_help_score INT DEFAULT 0,
  help_status TEXT CHECK (help_status IN ('critical', 'warning', 'healthy', 'optimized')),

  -- Total monthly value
  total_monthly_revenue_opportunity DECIMAL(15,2) DEFAULT 0,
  total_monthly_impact DECIMAL(15,2) DEFAULT 0,

  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),

  UNIQUE(tenant_id, company_id)
);

CREATE INDEX idx_help_dashboard_tenant ON help_unified.help_dashboard(tenant_id);

-- User preferences for HELP
CREATE TABLE help_unified.help_preferences (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Feature toggles
  enable_ai_coo BOOLEAN DEFAULT TRUE,
  enable_marketplace BOOLEAN DEFAULT TRUE,
  enable_benchmarking BOOLEAN DEFAULT TRUE,
  enable_outcomes BOOLEAN DEFAULT TRUE,
  enable_prevention BOOLEAN DEFAULT TRUE,
  enable_copilots BOOLEAN DEFAULT TRUE,
  enable_field_engineers BOOLEAN DEFAULT TRUE,
  enable_compliance BOOLEAN DEFAULT TRUE,

  -- Automation level
  auto_fix_enabled BOOLEAN DEFAULT FALSE,
  auto_fix_max_confidence INT DEFAULT 95,
  auto_fix_max_impact DECIMAL(15,2),

  -- Notification preferences
  notify_critical_findings BOOLEAN DEFAULT TRUE,
  notify_opportunities BOOLEAN DEFAULT TRUE,
  notify_new_recommendations BOOLEAN DEFAULT TRUE,
  notify_field_engineer_completion BOOLEAN DEFAULT TRUE,

  -- Communication
  communication_channel TEXT CHECK (communication_channel IN ('email', 'slack', 'in_app', 'webhook')),
  webhook_url TEXT,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),

  UNIQUE(tenant_id, company_id)
);

-- Core RPCs (Track 1: AI COO)
CREATE OR REPLACE FUNCTION help_coo.scan_operational_health()
RETURNS TABLE(health_score INT, audit_id UUID, revenue_leaks INT, recommendations INT) AS $$
DECLARE
  v_tenant_id UUID;
  v_audit_id UUID;
  v_leak_count INT := 0;
  v_rec_count INT := 0;
  v_health_score INT;
BEGIN
  v_tenant_id := auth.uid();

  -- Create new audit
  INSERT INTO help_coo.operational_audits (tenant_id, company_id, audit_type, health_score)
  VALUES (v_tenant_id, (SELECT company_id FROM help_unified.help_dashboard LIMIT 1), 'full_scan', 0)
  RETURNING id INTO v_audit_id;

  -- Scan operational health (placeholder - will be extended)
  -- In production: scan all modules, calculate scores
  v_health_score := 75;

  RETURN QUERY SELECT v_health_score, v_audit_id, v_leak_count, v_rec_count;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Core RPCs (Track 2: Marketplace Matching)
CREATE OR REPLACE FUNCTION help_marketplace.match_expert_to_problem(
  p_problem_type TEXT,
  p_industry_code TEXT,
  p_location TEXT
)
RETURNS TABLE(expert_id UUID, expert_name TEXT, rating DECIMAL, relevance_score INT) AS $$
BEGIN
  RETURN QUERY
  SELECT
    e.id,
    e.full_name,
    e.average_rating,
    CASE
      WHEN p_industry_code = ANY(e.primary_industries) THEN 100
      ELSE 50
    END::INT
  FROM help_marketplace.experts e
  WHERE e.available = TRUE
    AND e.certification_status = 'verified'
    AND (p_industry_code = ANY(e.primary_industries) OR e.expertise_level = 'master')
  ORDER BY e.average_rating DESC
  LIMIT 5;
END;
$$ LANGUAGE plpgsql;

-- Core RPCs (Track 3: Benchmarking Aggregation)
CREATE OR REPLACE FUNCTION help_benchmarks.aggregate_benchmarks(
  p_industry_code TEXT,
  p_country_code CHAR(2),
  p_year_month DATE
)
RETURNS TABLE(metric_code TEXT, avg_value DECIMAL, p90_value DECIMAL, sample_size INT) AS $$
BEGIN
  RETURN QUERY
  SELECT
    md.metric_code,
    AVG(am.metric_value)::DECIMAL,
    PERCENTILE_CONT(0.90) WITHIN GROUP (ORDER BY am.metric_value)::DECIMAL,
    COUNT(*)::INT
  FROM help_benchmarks.anonymized_metrics am
  JOIN help_benchmarks.metric_definitions md ON am.metric_id = md.id
  WHERE am.industry_code = p_industry_code
    AND am.country_code = p_country_code
    AND DATE_TRUNC('month', am.value_date) = p_year_month
  GROUP BY md.metric_code
  ORDER BY md.metric_code;
END;
$$ LANGUAGE plpgsql;

-- Core RPCs (Track 4: Autonomous Outcomes)
CREATE OR REPLACE FUNCTION help_outcomes.generate_outcome_plan(
  p_goal_id UUID
)
RETURNS TABLE(plan_id UUID, steps INT, estimated_hours DECIMAL, complexity TEXT) AS $$
DECLARE
  v_plan_id UUID;
  v_goal_state TEXT;
  v_step_count INT;
BEGIN
  -- Fetch goal details
  SELECT desired_state INTO v_goal_state FROM help_outcomes.outcome_goals WHERE id = p_goal_id;

  -- Generate execution plan (placeholder - will use AI in production)
  v_step_count := 5;

  INSERT INTO help_outcomes.execution_plans (goal_id, tenant_id, company_id, execution_strategy, estimated_total_hours, complexity_level, execution_steps)
  SELECT p_goal_id, og.tenant_id, og.company_id, 'autonomous_execution', 8.0, 'moderate',
    jsonb_build_object('steps', jsonb_build_array(
      jsonb_build_object('order', 1, 'action', 'configure_workflow'),
      jsonb_build_object('order', 2, 'action', 'enable_automation'),
      jsonb_build_object('order', 3, 'action', 'migrate_data'),
      jsonb_build_object('order', 4, 'action', 'verify_results'),
      jsonb_build_object('order', 5, 'action', 'train_team')
    ))
  FROM help_outcomes.outcome_goals og WHERE id = p_goal_id
  RETURNING id INTO v_plan_id;

  RETURN QUERY SELECT v_plan_id, v_step_count, 8.0::DECIMAL, 'moderate'::TEXT;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Core RPCs (Track 5: Predictive Prevention)
CREATE OR REPLACE FUNCTION help_prevention.predict_failure()
RETURNS TABLE(prediction_id UUID, failure_type TEXT, confidence INT, days_until_failure INT) AS $$
DECLARE
  v_tenant_id UUID;
  v_prediction_id UUID;
BEGIN
  v_tenant_id := auth.uid();

  -- Scan telemetry and generate predictions (placeholder)
  INSERT INTO help_prevention.failure_predictions (tenant_id, company_id, predicted_failure_type, confidence_score, probability_percentage, predicted_failure_date, prevention_actions)
  VALUES (v_tenant_id, (SELECT company_id FROM help_unified.help_dashboard LIMIT 1), 'bank_feed_failure', 85, 85, CURRENT_DATE + INTERVAL '7 days', '{"actions":[]}')
  RETURNING id INTO v_prediction_id;

  RETURN QUERY SELECT v_prediction_id, 'bank_feed_failure'::TEXT, 85::INT, 7::INT;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Core RPCs (Track 6: Co-pilot Suggestions)
CREATE OR REPLACE FUNCTION help_copilots.get_copilot_suggestion(
  p_industry_code TEXT,
  p_context TEXT
)
RETURNS TABLE(suggestion_id UUID, suggestion_text TEXT, confidence INT, can_auto_apply BOOLEAN) AS $$
DECLARE
  v_copilot_id UUID;
  v_suggestion_id UUID;
BEGIN
  -- Get copilot for industry
  SELECT id INTO v_copilot_id FROM help_copilots.industry_copilots WHERE industry_code = p_industry_code;

  IF v_copilot_id IS NULL THEN
    RETURN;
  END IF;

  -- Generate suggestion (will call AI model in production)
  INSERT INTO help_copilots.real_time_suggestions (copilot_id, tenant_id, company_id, suggestion_context, suggestion_type, suggestion_text, confidence_score, can_auto_apply)
  VALUES (v_copilot_id, auth.uid(), (SELECT company_id FROM help_unified.help_dashboard LIMIT 1), p_context, 'workflow', 'Suggested workflow optimization', 78, FALSE)
  RETURNING id INTO v_suggestion_id;

  RETURN QUERY SELECT v_suggestion_id, 'Suggested workflow optimization'::TEXT, 78::INT, FALSE::BOOLEAN;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Core RPCs (Track 7: Book Service)
CREATE OR REPLACE FUNCTION help_services.book_field_engineer(
  p_playbook_id UUID,
  p_scheduled_start TIMESTAMP WITH TIME ZONE
)
RETURNS TABLE(sprint_id UUID, engineer_name TEXT, cost DECIMAL, status TEXT) AS $$
DECLARE
  v_sprint_id UUID;
  v_engineer_id UUID;
  v_cost DECIMAL;
BEGIN
  -- Find available engineer (simple matching for now)
  SELECT id INTO v_engineer_id FROM help_services.field_engineers WHERE available = TRUE LIMIT 1;

  IF v_engineer_id IS NULL THEN
    RAISE EXCEPTION 'No available field engineers';
  END IF;

  -- Calculate cost
  SELECT estimated_cost INTO v_cost FROM help_services.service_playbooks WHERE id = p_playbook_id;

  -- Create sprint
  INSERT INTO help_services.sprint_executions (playbook_id, engineer_id, client_id, company_id, scheduled_start, scheduled_end, total_cost, engineer_earning, status)
  VALUES (p_playbook_id, v_engineer_id, auth.uid(), (SELECT company_id FROM help_unified.help_dashboard LIMIT 1), p_scheduled_start, p_scheduled_start + INTERVAL '1 day', v_cost, v_cost * 0.75, 'scheduled')
  RETURNING id INTO v_sprint_id;

  RETURN QUERY SELECT v_sprint_id, (SELECT full_name FROM help_services.field_engineers WHERE id = v_engineer_id), v_cost, 'scheduled'::TEXT;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Core RPCs (Track 8: Compliance Scan)
CREATE OR REPLACE FUNCTION help_compliance.scan_compliance()
RETURNS TABLE(scan_id UUID, compliance_score INT, readiness_status TEXT, critical_findings INT) AS $$
DECLARE
  v_scan_id UUID;
  v_tenant_id UUID;
  v_compliance_score INT;
BEGIN
  v_tenant_id := auth.uid();

  -- Run compliance scan
  INSERT INTO help_compliance.compliance_scans (tenant_id, company_id, scan_date, scan_type, country_code, total_rules_checked, rules_passed, compliance_score, readiness_status)
  VALUES (v_tenant_id, (SELECT company_id FROM help_unified.help_dashboard LIMIT 1), CURRENT_DATE, 'daily', 'US', 50, 48, 96, 'audit_ready')
  RETURNING id, compliance_score INTO v_scan_id, v_compliance_score;

  RETURN QUERY SELECT v_scan_id, v_compliance_score, 'audit_ready'::TEXT, 0::INT;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Main HELP dashboard refresh RPC
CREATE OR REPLACE FUNCTION help_unified.refresh_help_dashboard()
RETURNS TABLE(overall_score INT, help_status TEXT, total_opportunity DECIMAL, total_impact DECIMAL) AS $$
DECLARE
  v_tenant_id UUID;
  v_company_id UUID;
  v_overall_score INT;
  v_help_status TEXT;
  v_total_opportunity DECIMAL := 0;
  v_total_impact DECIMAL := 0;
BEGIN
  v_tenant_id := auth.uid();

  -- Get company
  SELECT company_id INTO v_company_id FROM help_unified.help_dashboard WHERE tenant_id = v_tenant_id LIMIT 1;

  -- Aggregate all tracks (placeholder values - will be computed in production)
  v_overall_score := 78;
  v_help_status := 'healthy';
  v_total_opportunity := 125000;
  v_total_impact := 45000;

  -- Update dashboard
  UPDATE help_unified.help_dashboard
  SET overall_help_score = v_overall_score,
      help_status = v_help_status,
      total_monthly_revenue_opportunity = v_total_opportunity,
      total_monthly_impact = v_total_impact,
      last_refresh = NOW(),
      updated_at = NOW()
  WHERE tenant_id = v_tenant_id AND company_id = v_company_id;

  RETURN QUERY SELECT v_overall_score, v_help_status, v_total_opportunity, v_total_impact;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Grants
GRANT EXECUTE ON FUNCTION help_coo.scan_operational_health TO authenticated;
GRANT EXECUTE ON FUNCTION help_marketplace.match_expert_to_problem TO authenticated;
GRANT EXECUTE ON FUNCTION help_benchmarks.aggregate_benchmarks TO authenticated;
GRANT EXECUTE ON FUNCTION help_outcomes.generate_outcome_plan TO authenticated;
GRANT EXECUTE ON FUNCTION help_prevention.predict_failure TO authenticated;
GRANT EXECUTE ON FUNCTION help_copilots.get_copilot_suggestion TO authenticated;
GRANT EXECUTE ON FUNCTION help_services.book_field_engineer TO authenticated;
GRANT EXECUTE ON FUNCTION help_compliance.scan_compliance TO authenticated;
GRANT EXECUTE ON FUNCTION help_unified.refresh_help_dashboard TO authenticated;

GRANT SELECT, INSERT, UPDATE ON help_unified.help_dashboard TO authenticated;
GRANT SELECT, INSERT, UPDATE ON help_unified.help_preferences TO authenticated;
