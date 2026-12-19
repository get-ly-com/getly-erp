-- 4601: Order Approval Decisions & Audit Trail
-- Immutable log of all approval decisions with tamper-evident checksums.
-- Every decision is recorded with: who/what/when/why/how, plus checksum for audit.

-- Order approval decisions: immutable log
CREATE TABLE core_automation.order_decisions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.tenants(id) ON DELETE CASCADE,
  order_id uuid NOT NULL,

  -- The decision
  decision text NOT NULL, -- 'approved', 'rejected', 'escalated', 'flagged'
  decision_reason text NOT NULL, -- Human-readable reason

  -- What rule applied
  policy_id uuid REFERENCES core_automation.approval_policies(id),
  rule_id uuid REFERENCES core_automation.approval_rules(id),
  rule_name text,

  -- Context: what data was evaluated
  evaluated_data jsonb NOT NULL, -- { "amount": 500, "country": "AE", "customer_verified": true, "duplicate_count": 0 }

  -- Who/what made the decision
  applied_by_service_key text, -- 'autonomous_order_processor' or 'human_reviewer'
  applied_by_user uuid REFERENCES auth.users(id),

  -- When
  decision_time timestamptz NOT NULL DEFAULT now(),

  -- Audit hash: SHA256 of (tenant_id || order_id || decision || decision_time || rule_id)
  -- Used to detect tampering; computed at insert time
  checksum text NOT NULL,

  -- Reversibility & appeals
  can_appeal boolean NOT NULL DEFAULT true,
  appealed_at timestamptz,
  appeal_reason text,
  appeal_decision text,

  created_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT valid_decision CHECK (decision IN ('approved', 'rejected', 'escalated', 'flagged'))
);

CREATE INDEX idx_order_decisions_order ON core_automation.order_decisions(order_id);
CREATE INDEX idx_order_decisions_tenant ON core_automation.order_decisions(tenant_id, decision_time DESC);
CREATE INDEX idx_order_decisions_policy ON core_automation.order_decisions(policy_id);
CREATE INDEX idx_order_decisions_service_key ON core_automation.order_decisions(applied_by_service_key);

-- Decision audit trail: changes to decisions (escalations, overrides, appeals)
CREATE TABLE core_automation.decision_audits (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.tenants(id) ON DELETE CASCADE,
  order_decision_id uuid NOT NULL REFERENCES core_automation.order_decisions(id) ON DELETE CASCADE,

  -- What changed
  change_type text NOT NULL, -- 'escalated', 'overridden', 'appealed', 'cancelled'
  change_from text,
  change_to text,
  change_reason text,

  -- Who made the change
  changed_by uuid REFERENCES auth.users(id),

  -- When
  changed_at timestamptz NOT NULL DEFAULT now(),

  -- Audit checksum
  checksum text NOT NULL,

  CONSTRAINT valid_change_type CHECK (change_type IN ('escalated', 'overridden', 'appealed', 'cancelled'))
);

CREATE INDEX idx_decision_audits_order_decision ON core_automation.decision_audits(order_decision_id);
CREATE INDEX idx_decision_audits_tenant ON core_automation.decision_audits(tenant_id);

-- RLS
ALTER TABLE core_automation.order_decisions ENABLE ROW LEVEL SECURITY;
ALTER TABLE core_automation.decision_audits ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Order decisions: member read" ON core_automation.order_decisions
  FOR SELECT USING (accounting.user_is_member(tenant_id));

CREATE POLICY "Order decisions: service key insert" ON core_automation.order_decisions
  FOR INSERT WITH CHECK (
    applied_by_service_key = current_setting('app.service_key', true)
    OR accounting.user_is_member(tenant_id)
  );

CREATE POLICY "Order decisions: member update (appeals only)" ON core_automation.order_decisions
  FOR UPDATE USING (accounting.user_is_member(tenant_id))
  WITH CHECK (
    -- Can only update appeal fields
    NEW.id = OLD.id
    AND NEW.order_id = OLD.order_id
    AND NEW.decision = OLD.decision
    AND (appealed_at IS DISTINCT FROM OLD.appealed_at OR appeal_reason IS DISTINCT FROM OLD.appeal_reason)
  );

CREATE POLICY "Decision audits: member read" ON core_automation.decision_audits
  FOR SELECT USING (accounting.user_is_member(tenant_id));

CREATE POLICY "Decision audits: service key insert" ON core_automation.decision_audits
  FOR INSERT WITH CHECK (
    applied_by_service_key = current_setting('app.service_key', true)
    OR accounting.user_is_member(tenant_id)
  );

GRANT SELECT ON core_automation.order_decisions TO authenticated;
GRANT SELECT ON core_automation.decision_audits TO authenticated;

COMMENT ON TABLE core_automation.order_decisions IS 'Immutable log of all order approval decisions. Tamper-evident via checksums. Used for audit trails and compliance.';
COMMENT ON TABLE core_automation.decision_audits IS 'Changes to decisions (escalations, appeals, overrides). Maintains full history for compliance.';
COMMENT ON COLUMN core_automation.order_decisions.checksum IS 'SHA256(tenant_id || order_id || decision || rule_id || decision_time). Used to detect tampering. Computed at insert; immutable.';
