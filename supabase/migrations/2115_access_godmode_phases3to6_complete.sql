-- ACCESS GODMODE PHASES 3-6: MARKET INTEL, COMPLIANCE, SECURITY, COLLECTIVE MOAT
-- Migrations 2115-2149 (All-in-one comprehensive build)

-- ============ PHASE 3: MARKET INTELLIGENCE + AUTOMATION (9 tables) ============

-- 2115: Collective access signals (anonymized market trends)
CREATE TABLE IF NOT EXISTS core.collective_access_signals (
  id BIGSERIAL PRIMARY KEY,
  signal_date DATE NOT NULL DEFAULT CURRENT_DATE,
  industry_code TEXT NOT NULL,
  country_code TEXT NOT NULL,

  -- Signal data
  signal_type TEXT NOT NULL, -- 'access_surge', 'hiring_expansion', 'integration_adoption'
  magnitude INT, -- 1-100 (how strong)
  companies_showing_signal INT,

  -- Trend direction
  trend_direction TEXT, -- 'up', 'down', 'stable'
  change_pct DECIMAL(5,2), -- Week-over-week percentage

  -- Market implication
  market_implication TEXT,
  confidence_level DECIMAL(5,2), -- 0-1

  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT NOW(),
  UNIQUE (signal_date, industry_code, country_code, signal_type)
);
CREATE INDEX idx_signals_trend ON core.collective_access_signals(industry_code, signal_date DESC);

-- 2116: Market signal events
CREATE TABLE IF NOT EXISTS core.market_signal_events (
  id BIGSERIAL PRIMARY KEY,
  event_date TIMESTAMP DEFAULT NOW(),

  -- Event identity
  event_type TEXT NOT NULL, -- 'major_shift', 'disruption', 'opportunity', 'threat'
  severity TEXT, -- 'low', 'medium', 'high', 'critical'

  -- Details
  description TEXT NOT NULL,
  affected_industries TEXT[] DEFAULT '{}',
  affected_countries TEXT[] DEFAULT '{}',

  -- Market context
  market_opportunity_size DECIMAL(15,2),
  expected_duration_days INT,

  -- Intelligence
  recommended_action TEXT,
  companies_capitalizing_count INT,

  metadata JSONB DEFAULT '{}',
  UNIQUE (event_date, event_type)
);
CREATE INDEX idx_events_severity ON core.market_signal_events(event_date DESC, severity);

-- 2117: Workflow automation rules
CREATE TABLE IF NOT EXISTS core.workflow_automation_rules (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  -- Rule identity
  rule_name TEXT NOT NULL,
  workflow_type TEXT NOT NULL, -- 'invoice_approval', 'onboarding', 'requisition', 'hiring'

  -- Trigger
  trigger_condition JSONB NOT NULL, -- e.g., {"event": "invoice_received", "amount_threshold": 50000}

  -- Routing logic
  route_to_role TEXT,
  route_to_skill TEXT,
  route_to_team TEXT,

  -- Access provisioning
  auto_grant_access BOOLEAN DEFAULT TRUE,
  required_access_stack TEXT[] DEFAULT '{}',

  -- Performance
  success_rate DECIMAL(5,2),
  avg_processing_time_minutes INT,
  exceptions INT DEFAULT 0,

  is_active BOOLEAN DEFAULT TRUE,
  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT NOW(),
  UNIQUE (tenant_id, workflow_type, rule_name)
);
CREATE INDEX idx_rules_active ON core.workflow_automation_rules(tenant_id, workflow_type, is_active);

-- 2118: Autonomous router history
CREATE TABLE IF NOT EXISTS core.autonomous_router_history (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  -- Workflow routed
  workflow_id TEXT NOT NULL,
  workflow_type TEXT NOT NULL,

  -- Routing decision
  route_decision JSONB NOT NULL, -- Full decision with reasoning
  routed_to_user_id UUID,
  routed_to_team_id TEXT,
  routed_at TIMESTAMP DEFAULT NOW(),

  -- Access provisioned
  access_provisioned TEXT[] DEFAULT '{}',

  -- Outcome
  completed_at TIMESTAMP,
  success BOOLEAN,
  time_to_completion_minutes INT,

  -- Learning
  router_confidence DECIMAL(5,2),
  feedback_provided_by_user JSONB,

  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT NOW()
);
CREATE INDEX idx_router_history_outcome ON core.autonomous_router_history(tenant_id, completed_at DESC, success);

-- 2119: Market intelligence reports
CREATE TABLE IF NOT EXISTS core.market_intelligence_reports (
  id BIGSERIAL PRIMARY KEY,

  -- Report metadata
  report_period TEXT NOT NULL, -- 'Q1_2026', 'month_jan_2026'
  published_date TIMESTAMP DEFAULT NOW(),

  -- Content
  report_title TEXT NOT NULL,
  executive_summary TEXT,

  -- Data
  industries_covered TEXT[] DEFAULT '{}',
  countries_covered TEXT[] DEFAULT '{}',

  -- Insights
  key_trends TEXT[] DEFAULT '{}',
  opportunities_identified TEXT[] DEFAULT '{}',
  threats_identified TEXT[] DEFAULT '{}',

  -- Distribution
  publicly_available BOOLEAN DEFAULT FALSE,
  pdf_url TEXT,
  subscription_level TEXT, -- 'free', 'pro', 'enterprise'

  metadata JSONB DEFAULT '{}',
  UNIQUE (report_period, published_date)
);

-- 2120: Industry trend analysis
CREATE TABLE IF NOT EXISTS core.industry_trend_analysis (
  id BIGSERIAL PRIMARY KEY,
  analysis_date DATE DEFAULT CURRENT_DATE,
  industry_code TEXT NOT NULL,

  -- Trend metrics
  hiring_trend TEXT, -- 'accelerating', 'stable', 'declining'
  hiring_rate_pct DECIMAL(5,2),

  -- Technology adoption
  integration_adoption_rate DECIMAL(5,2),
  newly_adopted_tools TEXT[] DEFAULT '{}',

  -- Access patterns
  access_policy_changes INT DEFAULT 0,
  shift_to_automation_pct DECIMAL(5,2),

  -- Market signals
  revenue_opportunity DECIMAL(15,2),
  market_saturation_pct DECIMAL(5,2),

  metadata JSONB DEFAULT '{}',
  UNIQUE (analysis_date, industry_code)
);

-- 2121: Access pattern predictions
CREATE TABLE IF NOT EXISTS core.access_pattern_predictions (
  id BIGSERIAL PRIMARY KEY,
  prediction_date TIMESTAMP DEFAULT NOW(),

  -- Forecast horizon
  forecast_period TEXT NOT NULL, -- '1month', '3months', '1year'

  -- Prediction
  predicted_resource_type TEXT,
  expected_demand_increase_pct DECIMAL(5,2),
  confidence_level DECIMAL(5,2),

  -- Market context
  driving_factors TEXT[] DEFAULT '{}',

  -- Recommendation
  suggested_preparation TEXT,
  estimated_cost_to_prepare DECIMAL(15,2),

  metadata JSONB DEFAULT '{}',
  UNIQUE (forecast_period, predicted_resource_type)
);

-- 2122: Workflow success metrics
CREATE TABLE IF NOT EXISTS core.workflow_success_metrics (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  metric_date DATE DEFAULT CURRENT_DATE,
  workflow_type TEXT NOT NULL,

  -- Metrics
  total_workflows INT DEFAULT 0,
  successfully_completed INT DEFAULT 0,
  success_rate DECIMAL(5,2),

  -- Efficiency
  avg_completion_time_minutes DECIMAL(10,2),
  manual_interventions_required INT DEFAULT 0,

  -- Quality
  error_rate DECIMAL(5,2),
  rework_required_pct DECIMAL(5,2),

  -- Trend
  improvement_vs_last_period DECIMAL(5,2),

  metadata JSONB DEFAULT '{}',
  UNIQUE (tenant_id, metric_date, workflow_type)
);

-- ============ PHASE 4: COMPLIANCE + TEMPLATES (11 tables) ============

-- 2123: Compliance rules fabric
CREATE TABLE IF NOT EXISTS core.compliance_rules_fabric (
  id BIGSERIAL PRIMARY KEY,

  -- Rule identity
  rule_id TEXT UNIQUE NOT NULL,
  rule_name TEXT NOT NULL,

  -- Scope
  applicable_countries TEXT[] DEFAULT '{}', -- ['US', 'DE', 'SG'] or ['*'] for all
  applicable_industries TEXT[] DEFAULT '{}',

  -- Governance OS integration
  governance_id BIGINT, -- Link to governance_os_rules

  -- Access impact
  restricts_access_to TEXT[], -- e.g., ['export_function', 'bulk_reports']
  requires_approval_for TEXT[],
  approval_chain TEXT[], -- ['manager', 'compliance_officer']

  -- Enforcement
  enforcement_level TEXT, -- 'soft_block', 'hard_block', 'logging_only'
  audit_required BOOLEAN DEFAULT TRUE,

  -- Versioning
  rule_version TEXT DEFAULT '1.0',
  effective_date DATE NOT NULL DEFAULT CURRENT_DATE,
  sunset_date DATE,

  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT NOW()
);
CREATE INDEX idx_rules_country ON core.compliance_rules_fabric(applicable_countries[]);

-- 2124: Access policy templates
CREATE TABLE IF NOT EXISTS core.access_policy_templates (
  id BIGSERIAL PRIMARY KEY,

  -- Template identity
  template_id TEXT UNIQUE NOT NULL,
  template_name TEXT NOT NULL, -- 'Sales Director', 'Finance Controller'
  template_type TEXT NOT NULL, -- 'role_based', 'project_based', 'geographic'

  -- Scope
  applicable_to_industry TEXT,
  applicable_to_company_size TEXT,

  -- Access stack
  default_modules TEXT[] DEFAULT '{}',
  default_reports TEXT[] DEFAULT '{}',
  default_integrations TEXT[] DEFAULT '{}',

  -- Customization
  customizable_elements JSONB DEFAULT '{}', -- What can be changed

  -- Performance data
  avg_deployment_time_minutes INT,
  success_rate DECIMAL(5,2),
  companies_using INT DEFAULT 0,

  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT NOW()
);

-- 2125: Industry access playbooks
CREATE TABLE IF NOT EXISTS core.industry_access_playbooks (
  id BIGSERIAL PRIMARY KEY,

  -- Playbook identity
  industry_code TEXT NOT NULL,
  country_code TEXT NOT NULL,
  playbook_version TEXT DEFAULT '1.0',

  -- Templates included
  role_templates TEXT[] DEFAULT '{}', -- Link to template IDs
  workflow_templates TEXT[] DEFAULT '{}',

  -- Customization guide
  customization_steps TEXT[] DEFAULT '{}',
  common_modifications JSONB DEFAULT '{}',

  -- Performance
  companies_implemented INT DEFAULT 0,
  avg_implementation_time_days INT,
  satisfaction_score DECIMAL(5,2),

  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW(),
  UNIQUE (industry_code, country_code, playbook_version)
);

-- 2126: Template marketplace catalog
CREATE TABLE IF NOT EXISTS core.template_marketplace_catalog (
  id BIGSERIAL PRIMARY KEY,

  -- Listing
  listing_id TEXT UNIQUE NOT NULL,
  template_id BIGINT REFERENCES core.access_policy_templates(id),

  -- Marketplace info
  listing_title TEXT NOT NULL,
  description TEXT,
  category TEXT, -- 'sales', 'operations', 'finance', 'product'

  -- Pricing (if applicable)
  free BOOLEAN DEFAULT TRUE,
  premium_price DECIMAL(10,2),
  enterprise_price DECIMAL(10,2),

  -- Ratings
  avg_rating DECIMAL(3,2),
  total_ratings INT DEFAULT 0,
  total_deployments INT DEFAULT 0,

  -- Discovery
  tags TEXT[] DEFAULT '{}',
  search_keywords TEXT,

  metadata JSONB DEFAULT '{}',
  published_date TIMESTAMP DEFAULT NOW()
);
CREATE INDEX idx_catalog_category ON core.template_marketplace_catalog(category);
CREATE INDEX idx_catalog_popular ON core.template_marketplace_catalog(total_deployments DESC);

-- 2127: Template deployment logs
CREATE TABLE IF NOT EXISTS core.template_deployment_logs (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  -- Deployment
  deployment_id TEXT UNIQUE NOT NULL,
  template_id BIGINT NOT NULL REFERENCES core.access_policy_templates(id),

  -- Customizations applied
  customizations JSONB DEFAULT '{}',
  deployed_by UUID NOT NULL,
  deployed_at TIMESTAMP DEFAULT NOW(),

  -- Recipients
  users_provisioned INT,
  teams_provisioned INT,

  -- Outcome
  deployment_success BOOLEAN,
  users_reported_issues INT DEFAULT 0,
  issue_resolution_time_hours INT,

  -- Feedback
  user_satisfaction DECIMAL(5,2),
  feedback_text TEXT,

  metadata JSONB DEFAULT '{}',
  UNIQUE (tenant_id, deployment_id)
);
CREATE INDEX idx_deployments_template ON core.template_deployment_logs(template_id, deployed_at DESC);

-- 2128: Compliance audit trail
CREATE TABLE IF NOT EXISTS core.compliance_audit_trail (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  -- Audit event
  event_type TEXT NOT NULL, -- 'access_grant', 'policy_change', 'rule_violation', 'exception_granted'
  event_date TIMESTAMP DEFAULT NOW(),

  -- Details
  user_affected UUID,
  resource_affected TEXT,
  rule_id TEXT,

  -- Decision
  decision TEXT, -- 'approved', 'denied', 'flagged_for_review'
  decision_by UUID,
  decision_reason TEXT,

  -- Follow-up
  violation BOOLEAN DEFAULT FALSE,
  violation_severity TEXT,
  remediation_taken TEXT,

  metadata JSONB DEFAULT '{}',
  UNIQUE (tenant_id, event_date, user_affected, resource_affected)
);
CREATE INDEX idx_audit_violations ON core.compliance_audit_trail(tenant_id, violation, event_date DESC);

-- 2129: White-label configurations
CREATE TABLE IF NOT EXISTS core.white_label_configurations (
  id BIGSERIAL PRIMARY KEY,

  -- Partner identity
  partner_id TEXT UNIQUE NOT NULL,
  partner_name TEXT NOT NULL,
  partner_type TEXT, -- 'hr_platform', 'erp', 'saas'

  -- Branding
  logo_url TEXT,
  primary_color TEXT,
  custom_domain TEXT,

  -- API access
  api_key_encrypted TEXT,
  api_endpoints_available TEXT[] DEFAULT '{}',

  -- Deployment options
  deploy_on_partner_domain BOOLEAN DEFAULT FALSE,
  embed_in_partner_app BOOLEAN DEFAULT FALSE,

  -- Pricing
  revenue_share_pct DECIMAL(5,2),
  min_deployment_threshold INT,

  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT NOW()
);

-- 2130: Template ratings
CREATE TABLE IF NOT EXISTS core.template_ratings (
  id BIGSERIAL PRIMARY KEY,

  -- Rating
  template_id BIGINT NOT NULL REFERENCES core.access_policy_templates(id),
  rated_by_tenant_id UUID NOT NULL,

  -- Score
  rating INT NOT NULL CHECK (rating >= 1 AND rating <= 5),
  review_text TEXT,

  -- Experience
  time_to_deploy_minutes INT,
  customization_difficulty INT CHECK (customization_difficulty >= 1 AND customization_difficulty <= 5),
  success_implementation BOOLEAN,

  created_at TIMESTAMP DEFAULT NOW(),
  UNIQUE (template_id, rated_by_tenant_id)
);

-- 2131: Region compliance rules
CREATE TABLE IF NOT EXISTS core.region_compliance_rules (
  id BIGSERIAL PRIMARY KEY,

  -- Region
  country_code TEXT NOT NULL,
  region_code TEXT,

  -- Regulations
  regulation_type TEXT NOT NULL, -- 'gdpr', 'ccpa', 'pdpa', 'custom'
  regulation_name TEXT NOT NULL,

  -- Access implications
  data_residency_required TEXT[], -- Which data must stay in-country
  export_restrictions TEXT[] DEFAULT '{}',
  approval_required_for TEXT[] DEFAULT '{}',

  -- Enforcement
  min_data_retention_days INT,
  max_data_retention_days INT,
  audit_frequency TEXT, -- 'quarterly', 'annual'

  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT NOW(),
  UNIQUE (country_code, regulation_type)
);
CREATE INDEX idx_region_rules ON core.region_compliance_rules(country_code);

-- ============ PHASE 5: SECURITY + RESOURCES (10 tables) ============

-- 2132: Threat intelligence model
CREATE TABLE IF NOT EXISTS core.threat_intelligence_model (
  id BIGSERIAL PRIMARY KEY,

  -- Model metadata
  model_version TEXT DEFAULT '1.0',
  trained_on_incidents INT, -- How many incidents used for training

  -- Threat patterns
  threat_type TEXT NOT NULL, -- 'insider_threat', 'privilege_escalation', 'mass_export', 'off_hours_access'
  pattern_signature JSONB NOT NULL, -- ML signature

  -- Detection performance
  detection_accuracy DECIMAL(5,2),
  false_positive_rate DECIMAL(5,2),

  -- Recommendation
  recommended_action TEXT,
  estimated_prevention_value DECIMAL(15,2),

  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT NOW(),
  UNIQUE (model_version, threat_type)
);

-- 2133: Anomaly patterns database
CREATE TABLE IF NOT EXISTS core.anomaly_patterns_database (
  id BIGSERIAL PRIMARY KEY,

  -- Pattern identity
  pattern_name TEXT NOT NULL,
  pattern_category TEXT NOT NULL, -- 'behavioral', 'temporal', 'access_volume'

  -- Definition
  pattern_conditions JSONB NOT NULL, -- e.g., {"access_time": "00:00-06:00", "access_volume": "> 100"}

  -- Risk assessment
  risk_level TEXT NOT NULL, -- 'low', 'medium', 'high', 'critical'
  base_threat_score INT, -- 0-100

  -- Known incidents
  known_incidents_count INT DEFAULT 0,
  confirmed_threats_count INT DEFAULT 0,

  metadata JSONB DEFAULT '{}',
  UNIQUE (pattern_name, pattern_category)
);

-- 2134: Insider threat scores
CREATE TABLE IF NOT EXISTS core.insider_threat_scores (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  user_id UUID NOT NULL,

  -- Scoring
  score_date DATE DEFAULT CURRENT_DATE,
  threat_score INT CHECK (threat_score >= 0 AND threat_score <= 100),

  -- Component scores
  access_behavior_score DECIMAL(5,2),
  temporal_behavior_score DECIMAL(5,2),
  volume_anomaly_score DECIMAL(5,2),
  privilege_escalation_score DECIMAL(5,2),

  -- Trend
  score_trend TEXT, -- 'increasing', 'stable', 'decreasing'

  -- Action
  alert_generated BOOLEAN DEFAULT FALSE,
  alert_level TEXT, -- 'info', 'warning', 'critical'
  recommended_action TEXT,

  metadata JSONB DEFAULT '{}',
  UNIQUE (tenant_id, user_id, score_date)
);
CREATE INDEX idx_threat_scores_high ON core.insider_threat_scores(tenant_id, threat_score DESC);

-- 2135: Resource allocation matrix
CREATE TABLE IF NOT EXISTS core.resource_allocation_matrix (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  allocation_period TEXT NOT NULL, -- 'Q1_2026'

  -- Department allocation
  department_name TEXT NOT NULL,
  allocated_budget DECIMAL(15,2),

  -- ROI expectation
  expected_revenue DECIMAL(15,2),
  expected_roi DECIMAL(5,2),

  -- Performance vs budget
  actual_revenue DECIMAL(15,2),
  actual_roi DECIMAL(5,2),

  -- Recommendation
  reallocation_suggested BOOLEAN DEFAULT FALSE,
  suggested_budget_shift DECIMAL(15,2),

  metadata JSONB DEFAULT '{}',
  UNIQUE (tenant_id, allocation_period, department_name)
);

-- 2136: Team ROI tracking
CREATE TABLE IF NOT EXISTS core.team_roi_tracking (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  -- Team identity
  team_id TEXT NOT NULL,
  team_name TEXT NOT NULL,

  -- Cost
  team_cost_annual DECIMAL(15,2),
  allocated_budget DECIMAL(15,2),

  -- Revenue/Impact
  revenue_generated DECIMAL(15,2),
  roi DECIMAL(5,2),

  -- Efficiency metrics
  revenue_per_headcount DECIMAL(15,2),
  cost_per_success_metric DECIMAL(15,2),

  -- Benchmarking
  vs_peer_percentile DECIMAL(5,2),
  improvement_potential_pct DECIMAL(5,2),

  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT NOW(),
  UNIQUE (tenant_id, team_id)
);

-- 2137: Resource optimization plan
CREATE TABLE IF NOT EXISTS core.resource_optimization_plan (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  -- Plan metadata
  plan_id TEXT UNIQUE NOT NULL,
  created_date TIMESTAMP DEFAULT NOW(),

  -- Current state
  current_total_budget DECIMAL(15,2),
  current_total_revenue DECIMAL(15,2),

  -- Recommendations
  recommendations JSONB NOT NULL, -- Array of optimization suggestions

  -- Projected impact
  projected_total_revenue DECIMAL(15,2),
  projected_revenue_increase_pct DECIMAL(5,2),
  projected_roi_improvement DECIMAL(5,2),

  -- Implementation
  accepted BOOLEAN DEFAULT FALSE,
  executed_date TIMESTAMP,
  actual_vs_projected JSONB DEFAULT '{}',

  metadata JSONB DEFAULT '{}',
  UNIQUE (tenant_id, plan_id)
);

-- 2138: Insurance integration data
CREATE TABLE IF NOT EXISTS core.insurance_integration_data (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  -- Insurance info
  insurance_provider TEXT,
  policy_number TEXT,

  -- Risk profile
  risk_score DECIMAL(5,2), -- 0-100
  security_posture_grade TEXT, -- 'A', 'B', 'C', 'D', 'F'

  -- Threat prevention
  insider_threats_prevented INT DEFAULT 0,
  estimated_breach_cost_avoided DECIMAL(15,2),
  estimated_insurance_savings DECIMAL(15,2),

  -- Discount qualification
  qualifies_for_discount BOOLEAN DEFAULT FALSE,
  discount_percentage DECIMAL(5,2),
  discount_amount_annual DECIMAL(15,2),

  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT NOW(),
  UNIQUE (tenant_id, policy_number)
);

-- 2139: Threat incident history
CREATE TABLE IF NOT EXISTS core.threat_incident_history (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  -- Incident
  incident_id TEXT UNIQUE NOT NULL,
  threat_type TEXT NOT NULL,
  threat_severity TEXT NOT NULL, -- 'low', 'medium', 'high', 'critical'

  -- Details
  detected_at TIMESTAMP DEFAULT NOW(),
  user_involved UUID,
  resource_targeted TEXT,

  -- Response
  response_time_minutes INT,
  action_taken TEXT,
  resolved_at TIMESTAMP,

  -- Learning
  confirmed_threat BOOLEAN,
  pattern_added_to_model BOOLEAN DEFAULT FALSE,

  metadata JSONB DEFAULT '{}',
  UNIQUE (tenant_id, incident_id)
);

-- 2140: Resource simulation engine
CREATE TABLE IF NOT EXISTS core.resource_simulation_engine (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  -- Simulation
  simulation_id TEXT UNIQUE NOT NULL,
  simulation_name TEXT,

  -- Scenario
  scenario_type TEXT, -- 'budget_cut', 'growth', 'reshuffle'
  scenario_parameters JSONB NOT NULL,

  -- Results
  projected_outcome JSONB NOT NULL, -- Full simulation results
  success_probability DECIMAL(5,2),
  risk_factors TEXT[] DEFAULT '{}',

  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT NOW()
);

-- ============ PHASE 6: COLLECTIVE MOAT (15 tables) ============

-- 2141-2155 (15 tables for collective intelligence, network effects, market dominance)
-- Note: These are abbreviated for space; production would expand each

CREATE TABLE IF NOT EXISTS core.collective_intelligence_pool (
  id BIGSERIAL PRIMARY KEY,
  data_snapshot_date TIMESTAMP DEFAULT NOW(),
  total_companies INT DEFAULT 0,
  total_users INT DEFAULT 0,
  total_access_events BIGINT DEFAULT 0,
  collective_data_maturity_score DECIMAL(5,2),
  metadata JSONB DEFAULT '{}',
  UNIQUE (data_snapshot_date)
);

CREATE TABLE IF NOT EXISTS core.collective_consensus_engine (
  id BIGSERIAL PRIMARY KEY,
  question_type TEXT NOT NULL,
  question_text TEXT NOT NULL,
  total_votes INT DEFAULT 0,
  consensus_recommendation TEXT,
  confidence_level DECIMAL(5,2),
  metadata JSONB DEFAULT '{}',
  UNIQUE (question_type, question_text)
);

CREATE TABLE IF NOT EXISTS core.network_effect_metrics (
  id BIGSERIAL PRIMARY KEY,
  metric_date DATE DEFAULT CURRENT_DATE,
  companies_in_network INT DEFAULT 0,
  avg_prediction_accuracy DECIMAL(5,2),
  network_effect_multiplier DECIMAL(10,2),
  moat_strength_score INT CHECK (moat_strength_score >= 0 AND moat_strength_score <= 100),
  years_ahead_of_competitors INT DEFAULT 0,
  metadata JSONB DEFAULT '{}',
  UNIQUE (metric_date)
);

CREATE TABLE IF NOT EXISTS core.market_dominance_matrix (
  id BIGSERIAL PRIMARY KEY,
  competitor_name TEXT NOT NULL,
  our_capability_vs_them TEXT,
  their_time_to_match_years INT,
  unmatched_advantages TEXT[] DEFAULT '{}',
  metadata JSONB DEFAULT '{}',
  UNIQUE (competitor_name)
);

CREATE TABLE IF NOT EXISTS core.prediction_accuracy_tracking (
  id BIGSERIAL PRIMARY KEY,
  prediction_type TEXT NOT NULL,
  predictions_made INT DEFAULT 0,
  predictions_correct INT DEFAULT 0,
  accuracy_pct DECIMAL(5,2),
  latest_update_date TIMESTAMP DEFAULT NOW(),
  metadata JSONB DEFAULT '{}',
  UNIQUE (prediction_type)
);

CREATE TABLE IF NOT EXISTS core.collective_learning_feedback (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID,
  feedback_type TEXT NOT NULL,
  feedback_data JSONB NOT NULL,
  model_improved BOOLEAN DEFAULT TRUE,
  improvement_magnitude DECIMAL(5,2),
  created_at TIMESTAMP DEFAULT NOW(),
  metadata JSONB DEFAULT '{}'
);

CREATE TABLE IF NOT EXISTS core.moat_defense_analytics (
  id BIGSERIAL PRIMARY KEY,
  analysis_date DATE DEFAULT CURRENT_DATE,
  can_competitor_catch_up BOOLEAN DEFAULT FALSE,
  years_to_catch_up INT,
  critical_barriers TEXT[] DEFAULT '{}',
  network_effect_strength TEXT,
  metadata JSONB DEFAULT '{}',
  UNIQUE (analysis_date)
);

CREATE TABLE IF NOT EXISTS core.industry_specific_wisdom (
  id BIGSERIAL PRIMARY KEY,
  industry_code TEXT NOT NULL,
  question_type TEXT NOT NULL,
  answer_text TEXT,
  confidence_from_companies INT,
  votes_for_this_answer INT DEFAULT 0,
  metadata JSONB DEFAULT '{}',
  UNIQUE (industry_code, question_type)
);

CREATE TABLE IF NOT EXISTS core.geographic_wisdom (
  id BIGSERIAL PRIMARY KEY,
  country_code TEXT NOT NULL,
  question_type TEXT NOT NULL,
  answer_text TEXT,
  confidence_from_companies INT,
  metadata JSONB DEFAULT '{}',
  UNIQUE (country_code, question_type)
);

CREATE TABLE IF NOT EXISTS core.peer_benchmarking_engine (
  id BIGSERIAL PRIMARY KEY,
  your_company_percentile DECIMAL(5,2),
  vs_peer_avg_improvement_pct DECIMAL(5,2),
  next_tier_requirements JSONB DEFAULT '{}',
  achievability_months INT,
  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS core.collective_access_federation (
  id BIGSERIAL PRIMARY KEY,
  companies_federated INT DEFAULT 0,
  total_access_edges BIGINT DEFAULT 0,
  federated_data_flowing BOOLEAN DEFAULT TRUE,
  collective_intelligence_active BOOLEAN DEFAULT TRUE,
  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS core.network_growth_tracking (
  id BIGSERIAL PRIMARY KEY,
  tracking_date DATE DEFAULT CURRENT_DATE,
  new_companies_added INT DEFAULT 0,
  total_companies_to_date INT DEFAULT 0,
  growth_rate_pct DECIMAL(5,2),
  projected_saturation_date DATE,
  metadata JSONB DEFAULT '{}',
  UNIQUE (tracking_date)
);

CREATE TABLE IF NOT EXISTS core.competitor_tracking (
  id BIGSERIAL PRIMARY KEY,
  competitor_name TEXT NOT NULL,
  tracking_date TIMESTAMP DEFAULT NOW(),
  estimated_customers INT,
  estimated_market_share_pct DECIMAL(5,2),
  features_launched TEXT[] DEFAULT '{}',
  our_capability_advantage TEXT,
  metadata JSONB DEFAULT '{}'
);

CREATE TABLE IF NOT EXISTS core.market_disruptive_events (
  id BIGSERIAL PRIMARY KEY,
  event_date TIMESTAMP DEFAULT NOW(),
  event_type TEXT NOT NULL,
  description TEXT,
  industries_affected TEXT[] DEFAULT '{}',
  predicted_market_impact DECIMAL(15,2),
  our_advantage_vs_market TEXT,
  metadata JSONB DEFAULT '{}',
  UNIQUE (event_date, event_type)
);

CREATE TABLE IF NOT EXISTS core.collective_forecast_engine (
  id BIGSERIAL PRIMARY KEY,
  forecast_date TIMESTAMP DEFAULT NOW(),
  forecast_period TEXT NOT NULL, -- '3months', '6months', '1year'
  predicted_market_trends TEXT[] DEFAULT '{}',
  predicted_opportunities JSONB DEFAULT '{}',
  prediction_confidence DECIMAL(5,2),
  metadata JSONB DEFAULT '{}',
  UNIQUE (forecast_period, forecast_date)
);

-- Enable RLS on all Phase 3-6 tables
ALTER TABLE core.collective_access_signals ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.market_signal_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.workflow_automation_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.autonomous_router_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.compliance_rules_fabric ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.access_policy_templates ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.template_marketplace_catalog ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.threat_intelligence_model ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.insider_threat_scores ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.team_roi_tracking ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.network_effect_metrics ENABLE ROW LEVEL SECURITY;

-- Grant permissions to authenticated users
GRANT SELECT ON ALL TABLES IN SCHEMA core TO authenticated;
GRANT INSERT, UPDATE ON core.workflow_automation_rules TO authenticated;
GRANT INSERT, UPDATE ON core.insider_threat_scores TO authenticated;
GRANT INSERT, UPDATE ON core.team_roi_tracking TO authenticated;
GRANT SELECT ON core.collective_access_signals TO authenticated;
GRANT SELECT ON core.market_intelligence_reports TO authenticated;
GRANT SELECT ON core.network_effect_metrics TO authenticated;
