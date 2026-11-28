-- Migration 1667: Automation Workflows
-- Structured workflows with triggers, conditions, actions, delays, and approval requirements

CREATE TYPE automation.condition_operator AS ENUM (
  'equals',
  'not_equals',
  'greater_than',
  'less_than',
  'greater_than_or_equal',
  'less_than_or_equal',
  'contains',
  'not_contains',
  'starts_with',
  'ends_with',
  'is_null',
  'is_not_null',
  'matches_regex',
  'in_list',
  'between_dates',
  'days_until_date_equal',
  'days_since_date_equal'
);

CREATE TYPE automation.action_type AS ENUM (
  'send_email',
  'send_sms',
  'send_whatsapp',
  'assign_to_user',
  'assign_to_group',
  'create_task',
  'create_notification',
  'update_field',
  'create_record',
  'send_webhook',
  'run_script',
  'pause_workflow'
);

-- Automation Workflows: structured trigger/condition/action schema
CREATE TABLE automation.automation_workflows (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  nl_description_id BIGINT NOT NULL REFERENCES automation.nl_automation_descriptions(id) ON DELETE CASCADE,
  created_by UUID NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,

  -- Trigger event configuration
  trigger_event automation.trigger_event_type NOT NULL,
  trigger_entity_type TEXT NOT NULL, -- 'invoice', 'payment', 'order', etc.
  trigger_config JSONB NOT NULL DEFAULT '{}'::jsonb,

  -- Conditions (array of condition objects)
  conditions_json JSONB NOT NULL DEFAULT '[]'::jsonb,
  -- [{field: 'days_overdue', operator: 'greater_than_or_equal', value: 30}, ...]

  -- Actions (array of action objects in execution order)
  actions_json JSONB NOT NULL DEFAULT '[]'::jsonb,
  -- [{type: 'send_email', template: 'overdue_reminder', recipient_field: 'customer.email'}, ...]

  -- Delays between actions (milliseconds)
  delay_between_actions_ms INT DEFAULT 0,
  delays_json JSONB NOT NULL DEFAULT '{}'::jsonb,
  -- {action_1_to_2: 1000, action_2_to_3: 5000}

  -- Approval requirement
  approval_required BOOLEAN DEFAULT false,
  approval_path TEXT[], -- ['manager', 'cfo']
  approval_timeout_hours INT DEFAULT 24,

  -- Workflow status
  status automation.workflow_status DEFAULT 'draft',

  -- Rate limiting and execution bounds
  max_executions_per_day INT,
  max_executions_per_month INT,
  execution_time_window_start TIME, -- e.g., 9:00 for business hours
  execution_time_window_end TIME,   -- e.g., 17:00
  execution_days_of_week INT[] DEFAULT '{0,1,2,3,4,5,6}'::INT[],

  -- Activation and scheduling
  activated_at TIMESTAMP,
  activated_by UUID REFERENCES auth.users(id),
  deactivated_at TIMESTAMP,
  deactivated_by UUID REFERENCES auth.users(id),
  deactivation_reason TEXT,

  -- Versioning
  version_num INT NOT NULL DEFAULT 1,
  previous_version_id BIGINT REFERENCES automation.automation_workflows(id),

  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now(),

  CONSTRAINT valid_time_window CHECK (
    (execution_time_window_start IS NULL AND execution_time_window_end IS NULL)
    OR (execution_time_window_start < execution_time_window_end)
  ),
  CONSTRAINT max_executions_sanity CHECK (
    (max_executions_per_day IS NULL OR max_executions_per_day > 0)
    AND (max_executions_per_month IS NULL OR max_executions_per_month > 0)
  )
);

CREATE INDEX idx_workflows_tenant_status ON automation.automation_workflows(tenant_id, status);
CREATE INDEX idx_workflows_nl_description ON automation.automation_workflows(nl_description_id);
CREATE INDEX idx_workflows_created_by ON automation.automation_workflows(created_by);
CREATE INDEX idx_workflows_active ON automation.automation_workflows(tenant_id, status)
  WHERE status = 'active';

-- Enable RLS
ALTER TABLE automation.automation_workflows ENABLE ROW LEVEL SECURITY;

-- Policies: users can only manage their own tenant's workflows
CREATE POLICY "workflows_tenant_isolation" ON automation.automation_workflows
  FOR ALL USING (tenant_id = auth.jwt() ->> 'tenant_id'::text OR auth.jwt() ->> 'role'::text = 'admin');

CREATE POLICY "workflows_insert" ON automation.automation_workflows
  FOR INSERT WITH CHECK (
    tenant_id = auth.jwt() ->> 'tenant_id'::text
    AND created_by = auth.uid()
  );

-- Grant permissions
GRANT SELECT, INSERT, UPDATE, DELETE ON automation.automation_workflows TO authenticated;

-- Function to validate workflow conditions
CREATE OR REPLACE FUNCTION automation.validate_workflow_conditions(
  p_conditions_json JSONB
)
RETURNS BOOLEAN AS $$
BEGIN
  -- Check that each condition has required fields
  IF NOT (p_conditions_json @> '"field"'::jsonb AND
          p_conditions_json @> '"operator"'::jsonb) THEN
    RETURN false;
  END IF;
  RETURN true;
END;
$$ LANGUAGE plpgsql IMMUTABLE;

-- Function to validate workflow actions
CREATE OR REPLACE FUNCTION automation.validate_workflow_actions(
  p_actions_json JSONB
)
RETURNS BOOLEAN AS $$
BEGIN
  -- Check that each action has required fields
  IF NOT (p_actions_json @> '"type"'::jsonb) THEN
    RETURN false;
  END IF;
  RETURN true;
END;
$$ LANGUAGE plpgsql IMMUTABLE;

-- Trigger to validate workflow structure before update
CREATE OR REPLACE FUNCTION automation.validate_workflow_before_save()
RETURNS TRIGGER AS $$
BEGIN
  IF NOT automation.validate_workflow_conditions(NEW.conditions_json) THEN
    RAISE EXCEPTION 'Invalid workflow conditions structure';
  END IF;

  IF NOT automation.validate_workflow_actions(NEW.actions_json) THEN
    RAISE EXCEPTION 'Invalid workflow actions structure';
  END IF;

  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trigger_validate_workflow_before_save
  BEFORE INSERT OR UPDATE ON automation.automation_workflows
  FOR EACH ROW
  EXECUTE FUNCTION automation.validate_workflow_before_save();

-- Comment on table
COMMENT ON TABLE automation.automation_workflows IS 'Structured automation workflows with triggers, conditions, actions, and approval requirements.';
COMMENT ON COLUMN automation.automation_workflows.conditions_json IS 'Array of conditions: [{field, operator, value}, ...]. All conditions AND''d together.';
COMMENT ON COLUMN automation.automation_workflows.actions_json IS 'Array of actions in execution order: [{type, template_id, recipient_field}, ...].';
COMMENT ON COLUMN automation.automation_workflows.execution_time_window_start IS 'Start time for workflow execution (e.g., 09:00). NULL = 24/7.';
