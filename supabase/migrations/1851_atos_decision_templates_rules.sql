-- ATOS Phase 1: Decision Templates & Rules Engine
-- Migration 1851: Defines how decisions are made for each trade

CREATE TABLE IF NOT EXISTS core.atos_decision_templates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  trade_id int NOT NULL REFERENCES core.trades(id) ON DELETE CASCADE,

  decision_type text NOT NULL,
  decision_name text NOT NULL,
  decision_description text,

  CONSTRAINT valid_template_type CHECK (decision_type IN (
    'invoice_approval', 'crew_assignment', 'tax_filing', 'email_send', 'contract_negotiation',
    'pricing_adjustment', 'hiring_approval', 'supplier_selection', 'route_optimization',
    'payment_collection', 'discount_approval', 'schedule_adjustment', 'budget_alert'
  )),

  -- Trigger Rules: When this decision should be considered
  trigger_rules jsonb NOT NULL,
  -- Example: { "threshold_days": 30, "invoice_amount_min": 5000, "status": "pending", "check_frequency": "hourly" }

  -- Decision Logic: HOW to make the decision
  logic_type text NOT NULL DEFAULT 'rule_based',
  logic_config jsonb NOT NULL,

  CONSTRAINT valid_logic_type CHECK (logic_type IN ('rule_based', 'ml_model', 'threshold', 'scoring')),

  -- Confidence Gates
  min_confidence_score numeric(3,2) DEFAULT 0.80,
  auto_execute_threshold numeric(3,2) DEFAULT 0.95,
  owner_notification_threshold numeric(3,2) DEFAULT 0.70,

  -- Owner Preferences for THIS Decision Type
  auto_execute_enabled bool DEFAULT false,
  require_owner_approval_below numeric(3,2) DEFAULT 0.80,
  notify_on_all bool DEFAULT true,

  -- Limits
  max_auto_execute_amount numeric(15,2), -- Don't auto-execute above this amount
  max_daily_executions int, -- Don't execute more than N times per day

  -- Metadata
  is_active bool DEFAULT true,
  created_at timestamp WITH TIME ZONE DEFAULT now(),
  updated_at timestamp WITH TIME ZONE DEFAULT now(),

  UNIQUE(trade_id, decision_type)
);

CREATE INDEX IF NOT EXISTS idx_decision_templates_trade_active
  ON core.atos_decision_templates(trade_id, is_active);

ALTER TABLE core.atos_decision_templates ENABLE ROW LEVEL SECURITY;

COMMENT ON TABLE core.atos_decision_templates IS 'ATOS decision templates: Rules for when and how to make decisions for each trade type.';
COMMENT ON COLUMN core.atos_decision_templates.trigger_rules IS 'Conditions that trigger this decision (e.g., invoice > $5K, overdue 30 days)';
COMMENT ON COLUMN core.atos_decision_templates.logic_config IS 'The algorithm/rules to determine the optimal decision';
COMMENT ON COLUMN core.atos_decision_templates.auto_execute_threshold IS 'If confidence >= this, auto-execute without owner approval';


-- Trade-Specific Rule Sets: Plumbing Example
INSERT INTO core.atos_decision_templates (
  trade_id, decision_type, decision_name, decision_description,
  trigger_rules, logic_type, logic_config,
  min_confidence_score, auto_execute_threshold, auto_execute_enabled
)
SELECT
  id,
  'crew_assignment',
  'Automatic Crew Routing',
  'Assign incoming jobs to available crew based on location, skills, and workload',
  jsonb_build_object(
    'trigger_event', 'new_job_created',
    'check_availability', true,
    'max_distance_km', 15
  ),
  'rule_based',
  jsonb_build_object(
    'scoring_factors', jsonb_build_object(
      'distance_weight', 0.4,
      'skill_match_weight', 0.35,
      'availability_weight', 0.15,
      'past_performance_weight', 0.1
    ),
    'assignment_method', 'highest_score'
  ),
  0.85,
  0.92,
  true
FROM core.trades
WHERE trade_code = 'plumbing'
  AND NOT EXISTS (
    SELECT 1 FROM core.atos_decision_templates
    WHERE trade_id = core.trades.id AND decision_type = 'crew_assignment'
  )
LIMIT 1;


-- Finance Decision Template: Invoice Auto-Approval
INSERT INTO core.atos_decision_templates (
  trade_id, decision_type, decision_name, decision_description,
  trigger_rules, logic_type, logic_config,
  min_confidence_score, auto_execute_threshold, auto_execute_enabled,
  max_auto_execute_amount, max_daily_executions
)
SELECT
  id,
  'invoice_approval',
  'Automatic Invoice Approval',
  'Approve invoices from verified suppliers under threshold amount',
  jsonb_build_object(
    'trigger_event', 'invoice_received',
    'supplier_verification_required', true,
    'invoice_age_days_min', 1
  ),
  'rule_based',
  jsonb_build_object(
    'checks', jsonb_build_object(
      'verify_supplier_trusted', true,
      'verify_amount_reasonable', true,
      'verify_date_in_range', true
    ),
    'approval_condition', 'all_checks_pass'
  ),
  0.90,
  0.96,
  true,
  5000,
  20
FROM core.trades
WHERE trade_code = 'accounting'
  AND NOT EXISTS (
    SELECT 1 FROM core.atos_decision_templates
    WHERE trade_id = core.trades.id AND decision_type = 'invoice_approval'
  )
LIMIT 1;
