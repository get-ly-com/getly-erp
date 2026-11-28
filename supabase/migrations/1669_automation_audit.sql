-- Migration 1669: Automation Audit Trail
-- Complete audit history of automation workflows: creation, modification, activation, failures

CREATE TYPE automation.audit_change_type AS ENUM (
  'created',
  'modified',
  'description_updated',
  'conditions_changed',
  'actions_changed',
  'approved',
  'rejected',
  'activated',
  'deactivated',
  'execution_failed',
  'execution_succeeded',
  'retry_scheduled',
  'approval_requested',
  'approval_granted',
  'approval_denied',
  'deleted',
  'restored'
);

-- Automation Audit: complete audit trail of all changes and executions
CREATE TABLE automation.automation_audit (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  workflow_id BIGINT NOT NULL REFERENCES automation.automation_workflows(id) ON DELETE CASCADE,

  -- Who made the change
  changed_by UUID NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  change_type automation.audit_change_type NOT NULL,

  -- What changed
  field_name TEXT,
  before_json JSONB,
  after_json JSONB,

  -- Change reason/notes
  reason TEXT,
  approval_notes TEXT,
  rejection_reason TEXT,

  -- IP and session info (optional)
  ip_address INET,
  user_agent TEXT,
  session_id TEXT,

  -- Related records
  related_test_id BIGINT REFERENCES automation.automation_tests(id) ON DELETE SET NULL,
  related_execution_id BIGINT, -- References automation.automation_executions (created in migration 1670)

  created_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_audit_workflow_id ON automation.automation_audit(workflow_id);
CREATE INDEX idx_audit_tenant_id ON automation.automation_audit(tenant_id);
CREATE INDEX idx_audit_changed_by ON automation.automation_audit(changed_by);
CREATE INDEX idx_audit_change_type ON automation.automation_audit(tenant_id, change_type);
CREATE INDEX idx_audit_created_at ON automation.automation_audit(tenant_id, created_at DESC);

-- Enable RLS
ALTER TABLE automation.automation_audit ENABLE ROW LEVEL SECURITY;

-- Policies: users can only see their own tenant's audit logs
CREATE POLICY "audit_tenant_isolation" ON automation.automation_audit
  FOR SELECT USING (tenant_id = auth.jwt() ->> 'tenant_id'::text OR auth.jwt() ->> 'role'::text = 'admin');

CREATE POLICY "audit_insert" ON automation.automation_audit
  FOR INSERT WITH CHECK (
    tenant_id = auth.jwt() ->> 'tenant_id'::text
    AND changed_by = auth.uid()
  );

-- Grant permissions
GRANT SELECT, INSERT ON automation.automation_audit TO authenticated;

-- Function to audit workflow changes
CREATE OR REPLACE FUNCTION automation.audit_workflow_change(
  p_workflow_id BIGINT,
  p_changed_by UUID,
  p_change_type automation.audit_change_type,
  p_field_name TEXT DEFAULT NULL,
  p_before JSONB DEFAULT NULL,
  p_after JSONB DEFAULT NULL,
  p_reason TEXT DEFAULT NULL,
  p_ip_address INET DEFAULT NULL
)
RETURNS BIGINT AS $$
DECLARE
  v_audit_id BIGINT;
BEGIN
  INSERT INTO automation.automation_audit (
    tenant_id,
    workflow_id,
    changed_by,
    change_type,
    field_name,
    before_json,
    after_json,
    reason,
    ip_address
  )
  SELECT
    w.tenant_id,
    p_workflow_id,
    p_changed_by,
    p_change_type,
    p_field_name,
    p_before,
    p_after,
    p_reason,
    p_ip_address
  FROM automation.automation_workflows w
  WHERE w.id = p_workflow_id
  RETURNING id INTO v_audit_id;

  RETURN v_audit_id;
END;
$$ LANGUAGE plpgsql;

-- Function to get audit history for a workflow
CREATE OR REPLACE FUNCTION automation.get_workflow_audit_history(
  p_workflow_id BIGINT,
  p_limit INT DEFAULT 50
)
RETURNS TABLE (
  audit_id BIGINT,
  changed_by UUID,
  change_type TEXT,
  field_name TEXT,
  reason TEXT,
  created_at TIMESTAMP
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    a.id,
    a.changed_by,
    a.change_type::TEXT,
    a.field_name,
    a.reason,
    a.created_at
  FROM automation.automation_audit a
  WHERE a.workflow_id = p_workflow_id
  ORDER BY a.created_at DESC
  LIMIT p_limit;
END;
$$ LANGUAGE plpgsql;

-- Function to get who approved a workflow
CREATE OR REPLACE FUNCTION automation.get_workflow_approval_history(
  p_workflow_id BIGINT
)
RETURNS TABLE (
  approved_by UUID,
  approved_at TIMESTAMP,
  approval_notes TEXT,
  change_type TEXT
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    a.changed_by,
    a.created_at,
    a.approval_notes,
    a.change_type::TEXT
  FROM automation.automation_audit a
  WHERE a.workflow_id = p_workflow_id
    AND a.change_type IN ('approved', 'approved', 'rejected')
  ORDER BY a.created_at DESC;
END;
$$ LANGUAGE plpgsql;

-- Trigger to automatically audit workflow status changes
CREATE OR REPLACE FUNCTION automation.audit_workflow_status_change()
RETURNS TRIGGER AS $$
BEGIN
  IF NEW.status != OLD.status THEN
    PERFORM automation.audit_workflow_change(
      NEW.id,
      auth.uid(),
      CASE
        WHEN NEW.status = 'approved' THEN 'approved'::automation.audit_change_type
        WHEN NEW.status = 'active' THEN 'activated'::automation.audit_change_type
        WHEN NEW.status = 'paused' THEN 'deactivated'::automation.audit_change_type
        ELSE 'modified'::automation.audit_change_type
      END,
      'status',
      to_jsonb(OLD.status),
      to_jsonb(NEW.status)
    );
  END IF;

  IF NEW.conditions_json != OLD.conditions_json THEN
    PERFORM automation.audit_workflow_change(
      NEW.id,
      auth.uid(),
      'conditions_changed'::automation.audit_change_type,
      'conditions_json',
      OLD.conditions_json,
      NEW.conditions_json
    );
  END IF;

  IF NEW.actions_json != OLD.actions_json THEN
    PERFORM automation.audit_workflow_change(
      NEW.id,
      auth.uid(),
      'actions_changed'::automation.audit_change_type,
      'actions_json',
      OLD.actions_json,
      NEW.actions_json
    );
  END IF;

  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trigger_audit_workflow_changes
  AFTER UPDATE ON automation.automation_workflows
  FOR EACH ROW
  EXECUTE FUNCTION automation.audit_workflow_status_change();

-- Comment on table
COMMENT ON TABLE automation.automation_audit IS 'Complete audit history of automation workflows: who changed what, when, and why. Tracks all activation, approval, failure, and modification events.';
COMMENT ON COLUMN automation.automation_audit.change_type IS 'Type of change: created, modified, activated, deactivated, approved, rejected, execution_failed, etc.';
COMMENT ON COLUMN automation.automation_audit.before_json IS 'Previous value before the change (for modifications and rollback audit).';
COMMENT ON COLUMN automation.automation_audit.after_json IS 'New value after the change.';
