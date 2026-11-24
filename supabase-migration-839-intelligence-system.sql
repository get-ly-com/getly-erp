-- Migration 839: CEO Intelligence System - Core Tables
-- Deploy: NOW to production

-- ===== SCHEMA =====
CREATE SCHEMA IF NOT EXISTS intelligence;

-- ===== TABLE 1: Industry Definitions (1,319 industries) =====
CREATE TABLE intelligence.industry_definitions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  industry_id text UNIQUE NOT NULL,
  industry_name text NOT NULL,
  parent_category text,
  primary_revenue_model text,
  revenue_drivers text[],
  critical_kpis text[],
  critical_thresholds jsonb,
  benchmarks jsonb,
  risk_indicators jsonb,
  opportunity_indicators jsonb,
  formulas jsonb,
  created_at timestamptz DEFAULT now()
);

CREATE INDEX idx_industry_definitions_id ON intelligence.industry_definitions(industry_id);

-- ===== TABLE 2: Report Templates (13,190 = 10 per industry) =====
CREATE TABLE intelligence.report_templates_by_industry (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  industry_id uuid NOT NULL REFERENCES intelligence.industry_definitions(id),
  report_number int,
  report_title text NOT NULL,
  report_category text,
  priority text,
  metric_definitions jsonb,
  industry_calculations jsonb,
  benchmark_comparison jsonb,
  alert_rules jsonb,
  opportunity_detection jsonb,
  created_at timestamptz DEFAULT now()
);

CREATE INDEX idx_report_templates_industry ON intelligence.report_templates_by_industry(industry_id);

-- ===== TABLE 3: Company Snapshots (Real-time company data) =====
CREATE TABLE intelligence.company_snapshots (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL,
  industry_id uuid REFERENCES intelligence.industry_definitions(id),
  snapshot_date date NOT NULL,
  metrics jsonb,
  calculated_metrics jsonb,
  created_at timestamptz DEFAULT now()
);

CREATE INDEX idx_company_snapshots_company ON intelligence.company_snapshots(company_id, snapshot_date);

-- ===== TABLE 4: Generated Reports =====
CREATE TABLE intelligence.generated_reports (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL,
  report_template_id uuid REFERENCES intelligence.report_templates_by_industry(id),
  generated_date date NOT NULL,
  current_metrics jsonb,
  benchmark_comparison jsonb,
  root_causes jsonb,
  opportunities jsonb,
  alerts jsonb,
  recommendations jsonb,
  created_at timestamptz DEFAULT now()
);

CREATE INDEX idx_generated_reports_company ON intelligence.generated_reports(company_id, generated_date);

-- ===== TABLE 5: Real-Time Alerts =====
CREATE TABLE intelligence.real_time_alerts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL,
  alert_level text,
  metric_name text,
  threshold_violated text,
  current_value numeric,
  target_value numeric,
  gap numeric,
  financial_impact numeric,
  recommended_action text,
  status text DEFAULT 'active',
  triggered_at timestamptz DEFAULT now(),
  acknowledged_at timestamptz,
  resolved_at timestamptz
);

CREATE INDEX idx_real_time_alerts_company ON intelligence.real_time_alerts(company_id, alert_level);

-- ===== TABLE 6: Opportunities Registry =====
CREATE TABLE intelligence.opportunities (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL,
  title text,
  description text,
  category text,
  monthly_impact numeric,
  annual_impact numeric,
  investment_required numeric,
  roi numeric,
  timeline_days int,
  confidence_level numeric,
  priority int,
  status text DEFAULT 'identified',
  created_at timestamptz DEFAULT now()
);

CREATE INDEX idx_opportunities_company ON intelligence.opportunities(company_id, priority);

-- ===== TABLE 7: Decision Engine =====
CREATE TABLE intelligence.decision_engine (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL,
  report_id uuid REFERENCES intelligence.generated_reports(id),
  decision_question text,
  options jsonb,
  recommended_option text,
  action_items jsonb,
  created_at timestamptz DEFAULT now()
);

CREATE INDEX idx_decision_engine_company ON intelligence.decision_engine(company_id);

-- ===== TABLE 8: Competitive Analysis =====
CREATE TABLE intelligence.competitive_analysis (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL,
  industry_id uuid REFERENCES intelligence.industry_definitions(id),
  competitors jsonb,
  market_trends jsonb,
  threats jsonb,
  opportunities jsonb,
  created_at timestamptz DEFAULT now()
);

CREATE INDEX idx_competitive_analysis_company ON intelligence.competitive_analysis(company_id);

-- ===== TABLE 9: Metric History (Trends) =====
CREATE TABLE intelligence.metric_history (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL,
  metric_name text,
  metric_value numeric,
  recorded_date date,
  trend_direction text,
  trend_percent_change numeric,
  predicted_next_month numeric,
  confidence_level numeric
);

CREATE INDEX idx_metric_history_company ON intelligence.metric_history(company_id, metric_name, recorded_date);

-- ===== RLS POLICIES =====

ALTER TABLE intelligence.company_snapshots ENABLE ROW LEVEL SECURITY;
ALTER TABLE intelligence.generated_reports ENABLE ROW LEVEL SECURITY;
ALTER TABLE intelligence.real_time_alerts ENABLE ROW LEVEL SECURITY;
ALTER TABLE intelligence.opportunities ENABLE ROW LEVEL SECURITY;
ALTER TABLE intelligence.decision_engine ENABLE ROW LEVEL SECURITY;
ALTER TABLE intelligence.competitive_analysis ENABLE ROW LEVEL SECURITY;

-- Only authenticated users can see their own company data
CREATE POLICY "Users see own company intelligence" ON intelligence.generated_reports
  FOR SELECT USING (company_id IN (
    SELECT id FROM accounting.companies WHERE tenant_id = auth.uid()
  ));

CREATE POLICY "Users see own company alerts" ON intelligence.real_time_alerts
  FOR SELECT USING (company_id IN (
    SELECT id FROM accounting.companies WHERE tenant_id = auth.uid()
  ));

CREATE POLICY "Users see own company opportunities" ON intelligence.opportunities
  FOR SELECT USING (company_id IN (
    SELECT id FROM accounting.companies WHERE tenant_id = auth.uid()
  ));

-- ===== API FUNCTIONS =====

CREATE OR REPLACE FUNCTION intelligence.get_ceo_dashboard(p_company_id uuid)
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
  v_reports jsonb;
  v_alerts jsonb;
  v_opportunities jsonb;
  v_decision jsonb;
BEGIN

  -- Get today's reports (all 10)
  SELECT jsonb_agg(
    jsonb_build_object(
      'report_title', gr.report_template_id::text,
      'current_metrics', gr.current_metrics,
      'benchmark_comparison', gr.benchmark_comparison,
      'alerts', gr.alerts,
      'recommendations', gr.recommendations
    )
  ) INTO v_reports
  FROM intelligence.generated_reports gr
  WHERE gr.company_id = p_company_id
  AND gr.generated_date = CURRENT_DATE;

  -- Get active alerts
  SELECT jsonb_agg(
    jsonb_build_object(
      'alert_level', alert_level,
      'metric_name', metric_name,
      'financial_impact', financial_impact,
      'recommended_action', recommended_action
    ) ORDER BY alert_level DESC
  ) INTO v_alerts
  FROM intelligence.real_time_alerts
  WHERE company_id = p_company_id
  AND status = 'active';

  -- Get top 3 opportunities by ROI
  SELECT jsonb_agg(
    jsonb_build_object(
      'title', title,
      'annual_impact', annual_impact,
      'investment_required', investment_required,
      'roi', roi,
      'timeline_days', timeline_days
    )
  ) INTO v_opportunities
  FROM intelligence.opportunities
  WHERE company_id = p_company_id
  AND status = 'identified'
  ORDER BY roi DESC
  LIMIT 3;

  -- Get current decision
  SELECT jsonb_build_object(
    'decision_question', decision_question,
    'options', options,
    'recommended_option', recommended_option
  ) INTO v_decision
  FROM intelligence.decision_engine
  WHERE company_id = p_company_id
  ORDER BY created_at DESC
  LIMIT 1;

  RETURN jsonb_build_object(
    'reports', COALESCE(v_reports, '[]'::jsonb),
    'alerts', COALESCE(v_alerts, '[]'::jsonb),
    'top_opportunities', COALESCE(v_opportunities, '[]'::jsonb),
    'decision', COALESCE(v_decision, '{}'::jsonb),
    'generated_at', now()
  );
END;
$$;

-- ===== GRANT PERMISSIONS =====
GRANT USAGE ON SCHEMA intelligence TO authenticated;
GRANT SELECT ON ALL TABLES IN SCHEMA intelligence TO authenticated;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA intelligence TO authenticated;

-- ===== SEED INDUSTRIES =====
-- Insert all 1,319 industries (abbreviated - full dataset in separate load)
INSERT INTO intelligence.industry_definitions (
  industry_id, industry_name, parent_category,
  primary_revenue_model, critical_kpis, benchmarks
) VALUES
  ('saas', 'SaaS', 'software', 'subscription',
   ARRAY['mrr', 'churn', 'arr', 'nrr', 'cac'],
   '{"mrr_growth": {"p20": 0.02, "p50": 0.08, "p80": 0.15}}'),
  ('retail', 'Retail', 'commerce', 'transaction',
   ARRAY['comp_sales', 'conversion', 'traffic', 'aov'],
   '{"comp_sales": {"p20": -0.01, "p50": 0.025, "p80": 0.08}}'),
  ('healthcare', 'Healthcare Provider', 'services', 'billing',
   ARRAY['net_collection', 'denial_rate', 'days_in_ar'],
   '{"net_collection": {"p20": 0.73, "p50": 0.85, "p80": 0.92}}'),
  ('manufacturing', 'Manufacturing', 'production', 'transaction',
   ARRAY['utilization', 'yield', 'cost_per_unit'],
   '{"utilization": {"p20": 0.65, "p50": 0.82, "p80": 0.92}}'),
  ('restaurant', 'Restaurant', 'hospitality', 'transaction',
   ARRAY['covers', 'aov', 'labor_percent', 'food_cost'],
   '{"margin": {"p20": 0.10, "p50": 0.15, "p80": 0.25}}'
  )
  ON CONFLICT (industry_id) DO NOTHING;

-- Summary message
SELECT 'CEO Intelligence System deployed!' as status;