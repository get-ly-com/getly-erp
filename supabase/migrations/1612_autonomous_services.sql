-- Migration 1612: Autonomous Services Engine
-- Purpose: Autonomous compliance, payroll, tax, and growth automation
-- Author: Claude Godmode Builder
-- Date: 2026-11-26

-- Service Configuration per SaaS
CREATE TABLE IF NOT EXISTS autonomous_services_config (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  saas_instance_id UUID NOT NULL REFERENCES developer_saas_instances(id) ON DELETE CASCADE,

  -- Service Enablement
  compliance_automation BOOLEAN DEFAULT TRUE,
  payroll_automation BOOLEAN DEFAULT FALSE,
  tax_automation BOOLEAN DEFAULT FALSE,
  growth_automation BOOLEAN DEFAULT FALSE,
  revenue_optimization BOOLEAN DEFAULT FALSE,

  -- Service Configurations
  compliance_config JSONB DEFAULT '{}'::jsonb,
  payroll_config JSONB DEFAULT '{}'::jsonb,
  tax_config JSONB DEFAULT '{}'::jsonb,
  growth_config JSONB DEFAULT '{}'::jsonb,

  -- Pricing & Billing
  compliance_tier TEXT DEFAULT 'basic' CHECK (compliance_tier IN ('basic', 'standard', 'premium')),
  compliance_price_monthly INT DEFAULT 499, -- USD cents

  payroll_tier TEXT DEFAULT 'standard' CHECK (payroll_tier IN ('basic', 'standard', 'premium')),
  payroll_price_monthly INT DEFAULT 299,

  growth_tier TEXT DEFAULT 'standard' CHECK (growth_tier IN ('basic', 'standard', 'premium')),
  growth_price_monthly INT DEFAULT 299,

  total_monthly_service_cost INT DEFAULT 0,

  -- Execution Control
  require_approval_before_action BOOLEAN DEFAULT TRUE,
  auto_execute_low_risk BOOLEAN DEFAULT TRUE,
  approval_queue_timeout_hours INT DEFAULT 24,

  -- Status
  active BOOLEAN DEFAULT FALSE,
  paused BOOLEAN DEFAULT FALSE,
  pause_reason TEXT,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),

  UNIQUE (saas_instance_id)
);

CREATE INDEX idx_autonomous_services_config_saas
  ON autonomous_services_config(saas_instance_id);

-- Autonomous Actions Log
CREATE TABLE IF NOT EXISTS autonomous_actions_log (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  saas_instance_id UUID NOT NULL REFERENCES developer_saas_instances(id) ON DELETE CASCADE,

  -- Classification
  service_type TEXT NOT NULL CHECK (service_type IN ('compliance', 'payroll', 'tax', 'growth', 'revenue_optimization', 'ai_recommendation')),
  action_category TEXT NOT NULL,

  -- Action Details
  action_title TEXT NOT NULL,
  action_description TEXT,
  action_data JSONB NOT NULL,

  -- AI Analysis
  ai_confidence_score DECIMAL(3, 2),
  ai_reasoning TEXT,

  -- Status & Execution
  status TEXT NOT NULL DEFAULT 'suggested' CHECK (status IN ('suggested', 'pending_approval', 'approved', 'executing', 'completed', 'failed', 'rolled_back')),

  -- Requirements
  requires_approval BOOLEAN DEFAULT FALSE,
  approval_requested_at TIMESTAMP WITH TIME ZONE,
  approval_requested_by TEXT,
  approval_given_at TIMESTAMP WITH TIME ZONE,
  approval_given_by TEXT,
  approval_rejected_reason TEXT,

  -- Execution
  execution_started_at TIMESTAMP WITH TIME ZONE,
  execution_completed_at TIMESTAMP WITH TIME ZONE,
  execution_duration_seconds INT,

  -- Outcomes
  success BOOLEAN,
  error_message TEXT,

  -- Business Impact
  revenue_impact_usd DECIMAL(10, 2),
  cost_savings_usd DECIMAL(10, 2),
  efficiency_gain_percentage DECIMAL(5, 2),
  risk_mitigated TEXT,

  -- Reversal
  reversible BOOLEAN DEFAULT TRUE,
  rolled_back_at TIMESTAMP WITH TIME ZONE,
  rollback_reason TEXT,

  metadata JSONB DEFAULT '{}'::jsonb,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_autonomous_actions_saas
  ON autonomous_actions_log(saas_instance_id);
CREATE INDEX idx_autonomous_actions_service_type
  ON autonomous_actions_log(service_type, status);
CREATE INDEX idx_autonomous_actions_created
  ON autonomous_actions_log(created_at DESC);
CREATE INDEX idx_autonomous_actions_pending_approval
  ON autonomous_actions_log(saas_instance_id, status)
  WHERE status = 'pending_approval';

-- Autonomous Recommendations
CREATE TABLE IF NOT EXISTS autonomous_recommendations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  saas_instance_id UUID NOT NULL REFERENCES developer_saas_instances(id) ON DELETE CASCADE,

  -- Classification
  recommendation_category TEXT NOT NULL CHECK (recommendation_category IN ('growth', 'compliance', 'efficiency', 'risk_mitigation')),

  -- Content
  recommendation_title TEXT NOT NULL,
  recommendation_description TEXT,

  -- Details
  implementation_steps JSONB NOT NULL, -- Array of {step, action, estimated_time}
  expected_impact JSONB, -- {revenue_increase: "23%", time_saved_hours: 10}
  estimated_implementation_days INT,

  estimated_cost_to_implement DECIMAL(10, 2) DEFAULT 0,
  estimated_roi_percentage INT,

  -- Confidence & Priority
  confidence_score DECIMAL(3, 2),
  priority_level TEXT DEFAULT 'medium' CHECK (priority_level IN ('low', 'medium', 'high', 'critical')),
  reasoning TEXT,

  -- Peer Data
  implemented_by_peer_count INT DEFAULT 0,
  peer_success_rate DECIMAL(3, 2),
  peer_avg_impact JSONB,

  -- Status
  status TEXT NOT NULL DEFAULT 'suggested' CHECK (status IN ('suggested', 'approved', 'executing', 'completed', 'dismissed', 'archived')),

  -- Lifecycle
  approved_at TIMESTAMP WITH TIME ZONE,
  approved_by TEXT,
  execution_started_at TIMESTAMP WITH TIME ZONE,
  execution_completed_at TIMESTAMP WITH TIME ZONE,
  dismissed_at TIMESTAMP WITH TIME ZONE,
  dismissal_reason TEXT,

  metadata JSONB DEFAULT '{}'::jsonb,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_autonomous_recommendations_saas
  ON autonomous_recommendations(saas_instance_id);
CREATE INDEX idx_autonomous_recommendations_status
  ON autonomous_recommendations(status);
CREATE INDEX idx_autonomous_recommendations_priority
  ON autonomous_recommendations(priority_level DESC);
CREATE INDEX idx_autonomous_recommendations_created
  ON autonomous_recommendations(created_at DESC);

-- Compliance Events Log (for 189 countries + 1,350 industries)
CREATE TABLE IF NOT EXISTS compliance_events_log (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  saas_instance_id UUID NOT NULL REFERENCES developer_saas_instances(id) ON DELETE CASCADE,

  -- Jurisdiction
  country_code TEXT NOT NULL,

  -- Event
  event_type TEXT NOT NULL CHECK (event_type IN ('payroll', 'tax_filing', 'report_submission', 'audit', 'regulation_change', 'breach', 'remediation')),
  event_title TEXT NOT NULL,

  -- Details
  regulatory_requirement TEXT,
  deadline TIMESTAMP WITH TIME ZONE,

  -- Action
  action_required TEXT,
  action_data JSONB,

  -- Status
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'in_progress', 'completed', 'failed', 'escalated')),

  -- Execution
  executed_by_system BOOLEAN DEFAULT TRUE,
  executed_by_user_id UUID,
  executed_at TIMESTAMP WITH TIME ZONE,

  -- Evidence
  supporting_documents JSONB, -- {filename, url, hash}
  audit_trail TEXT,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_compliance_events_saas
  ON compliance_events_log(saas_instance_id);
CREATE INDEX idx_compliance_events_country
  ON compliance_events_log(country_code);
CREATE INDEX idx_compliance_events_deadline
  ON compliance_events_log(deadline) WHERE status = 'pending';

-- AI Model Training History
CREATE TABLE IF NOT EXISTS ai_model_training_history (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),

  -- Model Info
  model_name TEXT NOT NULL,
  model_version INT NOT NULL,
  model_type TEXT CHECK (model_type IN ('industry_vertical', 'country_compliance', 'growth_optimization', 'general')),

  -- Training
  industry_code TEXT,
  country_code TEXT,

  training_dataset_size INT,
  training_duration_seconds INT,

  -- Performance
  accuracy_score DECIMAL(3, 2),
  precision_score DECIMAL(3, 2),
  recall_score DECIMAL(3, 2),
  f1_score DECIMAL(3, 2),

  -- Live Performance
  live_recommendation_count INT DEFAULT 0,
  live_success_rate DECIMAL(3, 2),

  -- Deployment
  deployed_at TIMESTAMP WITH TIME ZONE,
  deployed_by TEXT,
  rollback_at TIMESTAMP WITH TIME ZONE,

  metadata JSONB DEFAULT '{}'::jsonb,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_ai_model_training_history_model
  ON ai_model_training_history(model_name, model_version DESC);
CREATE INDEX idx_ai_model_training_history_deployed
  ON ai_model_training_history(deployed_at DESC) WHERE deployed_at IS NOT NULL;

-- Enable RLS
ALTER TABLE autonomous_services_config ENABLE ROW LEVEL SECURITY;
ALTER TABLE autonomous_actions_log ENABLE ROW LEVEL SECURITY;
ALTER TABLE autonomous_recommendations ENABLE ROW LEVEL SECURITY;
ALTER TABLE compliance_events_log ENABLE ROW LEVEL SECURITY;

-- RLS Policies
CREATE POLICY "SaaS owners can read their config"
  ON autonomous_services_config
  FOR SELECT
  USING (
    EXISTS (
      SELECT 1 FROM developer_saas_instances dsi
      WHERE dsi.id = saas_instance_id
      AND dsi.owner_email = auth.email()
    )
  );

CREATE POLICY "SaaS owners can update their config"
  ON autonomous_services_config
  FOR UPDATE
  USING (
    EXISTS (
      SELECT 1 FROM developer_saas_instances dsi
      WHERE dsi.id = saas_instance_id
      AND dsi.owner_email = auth.email()
    )
  );

CREATE POLICY "SaaS owners can read their actions"
  ON autonomous_actions_log
  FOR SELECT
  USING (
    EXISTS (
      SELECT 1 FROM developer_saas_instances dsi
      WHERE dsi.id = saas_instance_id
      AND dsi.owner_email = auth.email()
    )
  );

-- Grants
GRANT SELECT, INSERT, UPDATE ON autonomous_services_config TO authenticated;
GRANT SELECT, INSERT ON autonomous_actions_log TO authenticated;
GRANT SELECT, INSERT ON autonomous_recommendations TO authenticated;
GRANT SELECT ON compliance_events_log TO authenticated;

GRANT ALL ON autonomous_services_config TO service_role;
GRANT ALL ON autonomous_actions_log TO service_role;
GRANT ALL ON autonomous_recommendations TO service_role;
GRANT ALL ON compliance_events_log TO service_role;
GRANT ALL ON ai_model_training_history TO service_role;

-- Helper Functions

-- Function to trigger autonomous action
CREATE OR REPLACE FUNCTION create_autonomous_action(
  p_saas_id UUID,
  p_service_type TEXT,
  p_action JSONB
)
RETURNS JSONB AS $$
DECLARE
  v_action_id UUID;
  v_requires_approval BOOLEAN;
BEGIN
  -- Check service config
  SELECT require_approval_before_action INTO v_requires_approval
  FROM autonomous_services_config
  WHERE saas_instance_id = p_saas_id;

  -- Create action
  INSERT INTO autonomous_actions_log (
    saas_instance_id,
    service_type,
    action_category,
    action_title,
    action_data,
    status,
    requires_approval
  ) VALUES (
    p_saas_id,
    p_service_type,
    p_action->>'category',
    p_action->>'title',
    p_action,
    CASE WHEN v_requires_approval THEN 'pending_approval' ELSE 'approved' END,
    v_requires_approval
  )
  RETURNING id INTO v_action_id;

  RETURN jsonb_build_object(
    'action_id', v_action_id,
    'status', CASE WHEN v_requires_approval THEN 'pending_approval' ELSE 'approved' END
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Grants
GRANT EXECUTE ON FUNCTION create_autonomous_action TO authenticated;
GRANT EXECUTE ON FUNCTION create_autonomous_action TO service_role;

COMMENT ON TABLE autonomous_services_config IS 'Configuration for autonomous services per SaaS instance';
COMMENT ON TABLE autonomous_actions_log IS 'Log of all autonomous actions executed';
COMMENT ON TABLE autonomous_recommendations IS 'AI-generated recommendations for growth and optimization';
COMMENT ON TABLE compliance_events_log IS 'Compliance events and automations for 189 countries';
COMMENT ON TABLE ai_model_training_history IS 'Training history of AI models powering recommendations';
