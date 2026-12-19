-- 4600: Autonomous Approval Engine - Policy Storage
-- Foundation for AI-driven order processing with configurable rules.
-- Each tenant defines their approval policies and rules; AI applies them autonomously.

CREATE SCHEMA IF NOT EXISTS core_automation;

-- Approval policies: tenant-scoped rule sets for order/payment decisions
CREATE TABLE core_automation.approval_policies (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.tenants(id) ON DELETE CASCADE,
  policy_name text NOT NULL,
  description text,
  is_active boolean NOT NULL DEFAULT true,

  -- Default policy configuration (JSON schema)
  rules jsonb NOT NULL DEFAULT '{}', -- { "auto_approve_under_amount": 1000, "auto_reject_flags": ["fraud_detected", "duplicate"] }

  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  created_by uuid REFERENCES auth.users(id),

  CONSTRAINT unique_policy_per_tenant UNIQUE (tenant_id, policy_name)
);

CREATE INDEX idx_approval_policies_tenant ON core_automation.approval_policies(tenant_id, is_active);

-- Individual approval rules: atomic decision rules (priority-ordered)
CREATE TABLE core_automation.approval_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  policy_id uuid NOT NULL REFERENCES core_automation.approval_policies(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL,

  rule_type text NOT NULL, -- 'auto_approve', 'auto_reject', 'escalate', 'flag'
  rule_name text NOT NULL,
  description text,
  priority integer NOT NULL DEFAULT 100, -- 1-1000, lower = evaluated first
  is_active boolean NOT NULL DEFAULT true,

  -- Rule condition: SQL-safe JSON schema describing what triggers this rule
  condition jsonb NOT NULL, -- { "amount_threshold": 1000, "countries": ["AE", "SA"], "customer_verified": true }

  -- Rule action: what to do when condition matches
  action jsonb NOT NULL, -- { "action": "approve", "require_payment_method": true, "escalate_if": "payment_fails" }

  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT valid_rule_type CHECK (rule_type IN ('auto_approve', 'auto_reject', 'escalate', 'flag'))
);

CREATE INDEX idx_approval_rules_policy ON core_automation.approval_rules(policy_id, priority, is_active);
CREATE INDEX idx_approval_rules_tenant ON core_automation.approval_rules(tenant_id);

-- RLS: Approval policies and rules only visible to tenant members
ALTER TABLE core_automation.approval_policies ENABLE ROW LEVEL SECURITY;
ALTER TABLE core_automation.approval_rules ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Approval policies: member read/write" ON core_automation.approval_policies
  FOR ALL USING (accounting.user_is_member(tenant_id));

CREATE POLICY "Approval rules: member read/write" ON core_automation.approval_rules
  FOR ALL USING (accounting.user_is_member(tenant_id));

-- Grant public functions access
GRANT SELECT ON core_automation.approval_policies TO authenticated;
GRANT SELECT ON core_automation.approval_rules TO authenticated;

COMMENT ON TABLE core_automation.approval_policies IS 'Approval policy sets per tenant. Each policy contains multiple rules evaluated in priority order.';
COMMENT ON TABLE core_automation.approval_rules IS 'Individual approval rules: atomic conditions (e.g., "approve if amount < $1000 AND domestic AND verified")';
