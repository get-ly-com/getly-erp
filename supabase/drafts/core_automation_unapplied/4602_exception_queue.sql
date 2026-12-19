-- 4602: Exception Queue & Manual Review Tasks
-- Orders that don't match auto-approval rules or require human judgment.
-- Creates work items automatically; tracks resolution.

CREATE TABLE core_automation.exception_queue (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.tenants(id) ON DELETE CASCADE,
  order_id uuid NOT NULL,

  -- Exception classification
  exception_type text NOT NULL, -- 'policy_mismatch', 'amount_exceeds_threshold', 'unverified_customer', 'duplicate', 'payment_failed', 'manual_requested'
  severity text NOT NULL DEFAULT 'medium', -- 'low', 'medium', 'high', 'critical'

  -- Details for the reviewer
  details jsonb NOT NULL, -- { "reason": "Customer not verified", "policy_rule_attempted": "...", "customer_id": "...", "amount": 5000 }

  -- Workflow state
  status text NOT NULL DEFAULT 'pending', -- 'pending', 'in_review', 'resolved', 'escalated', 'cancelled'
  assigned_to uuid REFERENCES auth.users(id),

  -- Resolution
  resolved_at timestamptz,
  resolution text, -- 'approved', 'rejected', 'escalated_to_manager'
  resolution_notes text,
  resolved_by uuid REFERENCES auth.users(id),

  -- SLA tracking
  created_at timestamptz NOT NULL DEFAULT now(),
  priority_at timestamptz DEFAULT now() + (CASE
    WHEN severity = 'critical' THEN '15 minutes'::interval
    WHEN severity = 'high' THEN '1 hour'::interval
    WHEN severity = 'medium' THEN '4 hours'::interval
    ELSE '1 day'::interval
  END),
  sla_breached_at timestamptz,

  -- Retry tracking
  attempt_count integer NOT NULL DEFAULT 1,
  last_attempt_at timestamptz,
  next_attempt_at timestamptz,

  CONSTRAINT valid_exception_type CHECK (exception_type IN (
    'policy_mismatch', 'amount_exceeds_threshold', 'unverified_customer',
    'duplicate', 'payment_failed', 'manual_requested', 'fraud_detected', 'missing_data'
  )),
  CONSTRAINT valid_status CHECK (status IN ('pending', 'in_review', 'resolved', 'escalated', 'cancelled')),
  CONSTRAINT valid_severity CHECK (severity IN ('low', 'medium', 'high', 'critical')),
  CONSTRAINT valid_resolution CHECK (resolution IS NULL OR resolution IN ('approved', 'rejected', 'escalated_to_manager', 'retry_later'))
);

CREATE INDEX idx_exception_queue_tenant_status ON core_automation.exception_queue(tenant_id, status, priority_at);
CREATE INDEX idx_exception_queue_order ON core_automation.exception_queue(order_id);
CREATE INDEX idx_exception_queue_assigned_to ON core_automation.exception_queue(assigned_to, status);
CREATE INDEX idx_exception_queue_sla ON core_automation.exception_queue(tenant_id, sla_breached_at NULLS FIRST);

-- Exception notes: discussion/notes on exception resolution
CREATE TABLE core_automation.exception_notes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  exception_id uuid NOT NULL REFERENCES core_automation.exception_queue(id) ON DELETE CASCADE,

  note_text text NOT NULL,
  noted_by uuid REFERENCES auth.users(id),
  noted_at timestamptz NOT NULL DEFAULT now(),

  is_internal boolean DEFAULT false -- Internal only, not shown to customer
);

CREATE INDEX idx_exception_notes_exception ON core_automation.exception_notes(exception_id);

-- RLS
ALTER TABLE core_automation.exception_queue ENABLE ROW LEVEL SECURITY;
ALTER TABLE core_automation.exception_notes ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Exception queue: member read" ON core_automation.exception_queue
  FOR SELECT USING (accounting.user_is_member(tenant_id));

CREATE POLICY "Exception queue: service key insert" ON core_automation.exception_queue
  FOR INSERT WITH CHECK (
    applied_by_service_key = current_setting('app.service_key', true)
    OR accounting.user_is_member(tenant_id)
  );

CREATE POLICY "Exception queue: member update (only assigned/resolver)" ON core_automation.exception_queue
  FOR UPDATE USING (
    accounting.user_is_member(tenant_id)
    AND (assigned_to = auth.uid() OR resolved_by = auth.uid() OR auth.uid() IN (
      SELECT user_id FROM accounting.company_members WHERE company_id IN (
        SELECT company_id FROM accounting.company_members WHERE user_id = auth.uid()
      ) AND role IN ('owner', 'admin', 'manager')
    ))
  );

CREATE POLICY "Exception notes: member read/write" ON core_automation.exception_notes
  FOR ALL USING (
    accounting.user_is_member((SELECT tenant_id FROM core_automation.exception_queue WHERE id = exception_id))
  );

GRANT SELECT ON core_automation.exception_queue TO authenticated;
GRANT SELECT ON core_automation.exception_notes TO authenticated;

COMMENT ON TABLE core_automation.exception_queue IS 'Manual review queue for orders that cannot be auto-approved. Auto-populated by approval engine; monitored by humans or escalation agents.';
COMMENT ON TABLE core_automation.exception_notes IS 'Discussion thread on each exception. Internal notes (not shown externally), status updates, resolution justification.';
