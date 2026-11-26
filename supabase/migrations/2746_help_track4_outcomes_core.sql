-- HELP GODMODE TRACK 4: Autonomous Outcome Delivery (Migrations 2746-2760)
-- Production-level autonomous execution engine for business outcome delivery

CREATE SCHEMA IF NOT EXISTS help_outcomes;

-- Outcome goals (what customers want to achieve)
CREATE TABLE help_outcomes.outcome_goals (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Goal definition
  goal_name TEXT NOT NULL,
  outcome_type TEXT NOT NULL CHECK (outcome_type IN (
    'close_faster', 'reduce_errors', 'improve_collection', 'cut_costs',
    'increase_revenue', 'improve_margins', 'reduce_waste', 'accelerate_pipeline'
  )),

  -- Specific target
  current_state TEXT NOT NULL,
  desired_state TEXT NOT NULL,
  improvement_percentage INT,
  improvement_value DECIMAL(15,2),

  -- Module scope
  primary_module TEXT,
  secondary_modules TEXT[] DEFAULT '{}',

  -- Timeline
  goal_start_date DATE DEFAULT CURRENT_DATE,
  goal_target_date DATE NOT NULL,

  -- Priority & importance
  priority INT CHECK (priority >= 1 AND priority <= 5),
  business_impact TEXT,

  status TEXT DEFAULT 'proposed' CHECK (status IN ('proposed', 'approved', 'in_progress', 'completed', 'abandoned')),
  approval_date TIMESTAMP WITH TIME ZONE,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_outcome_goals_tenant ON help_outcomes.outcome_goals(tenant_id, status);
CREATE INDEX idx_outcome_goals_target_date ON help_outcomes.outcome_goals(goal_target_date);

-- Execution plans (AI-generated step-by-step)
CREATE TABLE help_outcomes.execution_plans (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  goal_id UUID NOT NULL REFERENCES help_outcomes.outcome_goals(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Plan generation
  generated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  generated_by TEXT DEFAULT 'help_ai_outcome_engine',

  -- Execution approach
  execution_strategy TEXT,
  estimated_total_hours DECIMAL(5,2),
  estimated_implementation_days INT,

  -- Complexity assessment
  complexity_level TEXT CHECK (complexity_level IN ('trivial', 'simple', 'moderate', 'complex', 'very_complex')),
  manual_intervention_required BOOLEAN DEFAULT TRUE,
  manual_intervention_percentage INT CHECK (manual_intervention_percentage >= 0 AND manual_intervention_percentage <= 100),

  -- Risk assessment
  risk_level TEXT CHECK (risk_level IN ('none', 'low', 'medium', 'high', 'critical')),
  rollback_possible BOOLEAN DEFAULT TRUE,
  estimated_downtime_minutes INT DEFAULT 0,

  -- Plan JSON structure
  execution_steps JSONB NOT NULL, -- { steps: [ { order, action, workflows, settings, approval_required } ] }

  -- Approval
  requires_user_approval BOOLEAN DEFAULT TRUE,
  user_approval_date TIMESTAMP WITH TIME ZONE,

  -- Status
  status TEXT DEFAULT 'pending_approval' CHECK (status IN ('pending_approval', 'approved', 'ready_to_execute', 'executing', 'completed', 'failed', 'rolled_back')),

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_execution_plans_goal ON help_outcomes.execution_plans(goal_id);
CREATE INDEX idx_execution_plans_status ON help_outcomes.execution_plans(status);

-- Workflow changes (atomic operations)
CREATE TABLE help_outcomes.workflow_changes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  plan_id UUID NOT NULL REFERENCES help_outcomes.execution_plans(id) ON DELETE CASCADE,
  goal_id UUID NOT NULL REFERENCES help_outcomes.outcome_goals(id),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Change details
  change_type TEXT NOT NULL CHECK (change_type IN (
    'reconfigure_workflow', 'enable_automation', 'adjust_settings',
    'create_rule', 'update_rule', 'data_migration', 'integration_config'
  )),

  -- Execution
  execution_order INT,
  executed_at TIMESTAMP WITH TIME ZONE,

  -- Configuration
  target_workflow TEXT,
  target_module TEXT,
  change_config JSONB NOT NULL,

  -- Validation
  pre_change_state JSONB,
  post_change_state JSONB,

  -- Approval
  requires_approval BOOLEAN DEFAULT FALSE,
  approval_status TEXT DEFAULT 'pending' CHECK (approval_status IN ('pending', 'approved', 'rejected', 'approved_with_rollback_plan')),

  -- Status
  status TEXT DEFAULT 'pending' CHECK (status IN ('pending', 'validating', 'ready', 'executing', 'completed', 'failed', 'rolled_back')),
  error_message TEXT,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_workflow_changes_plan ON help_outcomes.workflow_changes(plan_id, execution_order);
CREATE INDEX idx_workflow_changes_status ON help_outcomes.workflow_changes(status);

-- Approval requests (for user sign-off)
CREATE TABLE help_outcomes.approval_requests (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  plan_id UUID NOT NULL REFERENCES help_outcomes.execution_plans(id),
  change_id UUID REFERENCES help_outcomes.workflow_changes(id),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Approval details
  approval_type TEXT CHECK (approval_type IN ('plan_approval', 'change_approval', 'rollback_approval')),

  -- What needs approval
  change_summary TEXT NOT NULL,
  impact_assessment JSONB DEFAULT '{}',
  rollback_plan TEXT,

  -- Request status
  status TEXT DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected', 'escalated')),
  requested_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  response_deadline TIMESTAMP WITH TIME ZONE,

  -- Approval details
  approved_by UUID REFERENCES auth.users(id),
  approval_timestamp TIMESTAMP WITH TIME ZONE,
  approval_notes TEXT,

  -- Escalation
  escalated_to UUID REFERENCES auth.users(id),
  escalation_reason TEXT,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_approval_requests_plan ON help_outcomes.approval_requests(plan_id);
CREATE INDEX idx_approval_requests_tenant ON help_outcomes.approval_requests(tenant_id, status);

-- Outcome execution history
CREATE TABLE help_outcomes.execution_history (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  plan_id UUID NOT NULL REFERENCES help_outcomes.execution_plans(id),
  goal_id UUID NOT NULL REFERENCES help_outcomes.outcome_goals(id),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Execution window
  execution_start TIMESTAMP WITH TIME ZONE,
  execution_end TIMESTAMP WITH TIME ZONE,

  -- Execution details
  total_changes INT DEFAULT 0,
  successful_changes INT DEFAULT 0,
  failed_changes INT DEFAULT 0,
  rolled_back_changes INT DEFAULT 0,

  -- Performance
  actual_duration_hours DECIMAL(5,2),
  system_downtime_minutes INT DEFAULT 0,

  -- Logs
  execution_logs TEXT,
  error_logs TEXT,

  -- Verification
  verification_status TEXT DEFAULT 'pending',
  verification_date TIMESTAMP WITH TIME ZONE,
  verified_by UUID REFERENCES auth.users(id),

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_execution_history_goal ON help_outcomes.execution_history(goal_id);

-- Outcome impact tracking
CREATE TABLE help_outcomes.outcome_impact (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  goal_id UUID NOT NULL REFERENCES help_outcomes.outcome_goals(id),
  plan_id UUID NOT NULL REFERENCES help_outcomes.execution_plans(id),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Measurement period
  measurement_date DATE DEFAULT CURRENT_DATE,
  days_since_completion INT,

  -- Actual vs target
  baseline_value DECIMAL(15,2),
  current_value DECIMAL(15,2),
  target_value DECIMAL(15,2),

  -- Performance
  achievement_percentage INT CHECK (achievement_percentage >= 0 AND achievement_percentage <= 200),
  status TEXT CHECK (status IN ('on_track', 'ahead', 'behind', 'stalled')),

  -- Financial impact
  actual_impact_value DECIMAL(15,2),
  roi DECIMAL(5,2),

  -- Quality metrics
  quality_score DECIMAL(3,2),
  customer_satisfaction INT CHECK (customer_satisfaction >= 1 AND customer_satisfaction <= 10),

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_outcome_impact_goal ON help_outcomes.outcome_impact(goal_id, measurement_date DESC);

-- Grants
GRANT SELECT, INSERT, UPDATE ON help_outcomes.outcome_goals TO authenticated;
GRANT SELECT ON help_outcomes.execution_plans TO authenticated;
GRANT SELECT ON help_outcomes.workflow_changes TO authenticated;
GRANT SELECT, INSERT, UPDATE ON help_outcomes.approval_requests TO authenticated;
GRANT SELECT ON help_outcomes.outcome_impact TO authenticated;

-- RLS Policies
ALTER TABLE help_outcomes.outcome_goals ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Users see own goals" ON help_outcomes.outcome_goals
  FOR SELECT USING (tenant_id = auth.uid());
CREATE POLICY "Users create own goals" ON help_outcomes.outcome_goals
  FOR INSERT WITH CHECK (tenant_id = auth.uid());
