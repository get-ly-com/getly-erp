-- 5004: Exception Handling & Autonomous Resolution
-- Automated detection and resolution of supply chain exceptions

CREATE TABLE core_automation.supply_chain_exceptions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.tenants(id) ON DELETE CASCADE,

  exception_type text NOT NULL, -- 'stock_out', 'delay', 'damage', 'quality_issue', 'price_spike', 'supplier_failure'

  severity text DEFAULT 'medium', -- 'critical', 'high', 'medium', 'low'

  -- Context
  po_id uuid REFERENCES core_automation.purchase_orders(id) ON DELETE SET NULL,
  shipment_id uuid REFERENCES core_automation.fulfillment_shipments(id) ON DELETE SET NULL,
  supplier_id uuid REFERENCES core_automation.suppliers(id) ON DELETE SET NULL,

  sku text,

  -- Exception details
  exception_data jsonb NOT NULL, -- Detailed context
  detection_method text, -- 'api_check', 'webhook', 'scheduled_check', 'manual_report'

  -- Detection & timing
  detected_at timestamptz DEFAULT now(),
  impact_start_time timestamptz,
  estimated_resolution_time timestamptz,

  -- Status & resolution
  status text DEFAULT 'open', -- open, assigned, in_progress, resolved, escalated, cancelled

  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

CREATE INDEX idx_exceptions_tenant ON core_automation.supply_chain_exceptions(tenant_id, status);
CREATE INDEX idx_exceptions_severity ON core_automation.supply_chain_exceptions(tenant_id, severity)
  WHERE status = 'open';
CREATE INDEX idx_exceptions_type ON core_automation.supply_chain_exceptions(exception_type, status);

-- Exception resolution strategies
CREATE TABLE core_automation.exception_resolution_strategies (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),

  exception_type text NOT NULL, -- Applies to this exception type
  priority integer DEFAULT 1, -- Lower = try first

  strategy_name text NOT NULL,

  -- When to apply
  applies_to_severity text[] DEFAULT ARRAY['critical', 'high', 'medium', 'low'],
  applies_to_supplier_attributes jsonb, -- e.g., {"is_primary": true}

  -- What to do
  resolution_steps jsonb NOT NULL, -- Array of actions

  -- Escalation
  if_unsuccessful_escalate_to text, -- 'human_review', 'supplier_contact', 'emergency_sourcing'
  escalation_timeout_minutes integer DEFAULT 60,

  is_automated boolean DEFAULT true,
  requires_approval boolean DEFAULT false,

  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

CREATE INDEX idx_resolution_strategies_type ON core_automation.exception_resolution_strategies(exception_type);

-- Exception resolution log
CREATE TABLE core_automation.exception_resolutions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  exception_id uuid NOT NULL REFERENCES core_automation.supply_chain_exceptions(id) ON DELETE CASCADE,

  strategy_id uuid REFERENCES core_automation.exception_resolution_strategies(id) ON DELETE SET NULL,

  status text DEFAULT 'pending', -- pending, in_progress, successful, failed, escalated

  -- Resolution details
  resolution_action text, -- e.g., 'reroute_to_alternate_supplier'
  action_data jsonb,

  -- Who/what triggered the resolution
  resolved_by text, -- 'autonomous_agent', 'human_review', 'manual_intervention'
  resolved_by_name text,

  -- Timeline
  resolution_started_at timestamptz DEFAULT now(),
  resolution_completed_at timestamptz,
  resolution_time_minutes integer,

  -- Outcomes
  outcome_description text,
  outcome_metrics jsonb, -- e.g., {"cost_impact": -500, "time_saved_hours": 2}

  created_at timestamptz DEFAULT now()
);

CREATE INDEX idx_resolutions_exception ON core_automation.exception_resolutions(exception_id);

-- Stock-out emergency sourcing
CREATE TABLE core_automation.emergency_sourcing_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.tenants(id) ON DELETE CASCADE,

  exception_id uuid REFERENCES core_automation.supply_chain_exceptions(id) ON DELETE SET NULL,

  sku text NOT NULL,
  quantity_needed integer NOT NULL,

  urgency_level text NOT NULL, -- 'immediate', 'asap', 'within_24h', 'within_72h'

  -- Sourcing parameters
  acceptable_price_premium_pct numeric(5, 2) DEFAULT 50, -- Can spend 50% more
  acceptable_lead_time_days integer DEFAULT 7,

  status text DEFAULT 'created', -- created, searching, quotes_received, ordered, fulfilled

  -- Results
  found_suppliers jsonb, -- Array of matching suppliers with quotes
  selected_supplier_id uuid REFERENCES core_automation.suppliers(id),

  total_cost numeric(18, 2),
  additional_cost_vs_planned numeric(18, 2),

  created_at timestamptz DEFAULT now(),
  completed_at timestamptz
);

CREATE INDEX idx_emergency_sourcing_tenant ON core_automation.emergency_sourcing_requests(tenant_id, status);

-- Supplier alert/notification system
CREATE TABLE core_automation.supplier_alert_subscriptions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.tenants(id) ON DELETE CASCADE,

  alert_type text NOT NULL, -- 'stock_level', 'price_change', 'delivery_delay', 'quality_issue'

  supplier_id uuid REFERENCES core_automation.suppliers(id) ON DELETE CASCADE,
  sku text,

  -- Alert triggers
  threshold_value numeric,
  threshold_operator text, -- '>', '<', '>=', '<=', '==', 'change>pct'

  -- Notification settings
  notify_via text[] DEFAULT ARRAY['email', 'dashboard'], -- email, sms, dashboard, webhook
  notify_role text, -- 'procurement', 'supply_chain', 'finance', 'operations'

  is_active boolean DEFAULT true,
  created_at timestamptz DEFAULT now()
);

CREATE INDEX idx_alert_subscriptions_tenant ON core_automation.supplier_alert_subscriptions(tenant_id);

-- Failure prediction models (ML-ready)
CREATE TABLE core_automation.failure_predictions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  supplier_id uuid NOT NULL REFERENCES core_automation.suppliers(id) ON DELETE CASCADE,

  prediction_type text NOT NULL, -- 'delivery_delay', 'quality_issue', 'financial_risk', 'api_downtime'

  probability_pct numeric(5, 2) NOT NULL, -- 0-100

  confidence_score numeric(3, 2), -- 0-1

  -- Predictive factors
  contributing_factors jsonb,

  predicted_time_window jsonb, -- {"start": "2026-12-15", "end": "2026-12-20"}

  recommended_actions jsonb, -- Array of suggested mitigations

  created_at timestamptz DEFAULT now(),
  created_by text DEFAULT 'ml_model'
);

CREATE INDEX idx_failure_predictions_supplier ON core_automation.failure_predictions(supplier_id, created_at DESC);

-- Delay mitigation playbook
CREATE TABLE core_automation.delay_mitigation_playbook (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.tenants(id) ON DELETE CASCADE,

  po_id uuid NOT NULL REFERENCES core_automation.purchase_orders(id) ON DELETE CASCADE,

  initial_delivery_date date,
  current_predicted_date date,
  delay_days integer,

  -- Customer communication
  customer_notified boolean DEFAULT false,
  customer_notification_sent_at timestamptz,

  -- Mitigation options
  mitigation_options jsonb, -- Array of possible actions: expedite, partial shipment, substitute, refund
  selected_mitigation text,

  -- Expedite scenario
  expedite_cost numeric(18, 2),
  expedite_supplier_id uuid REFERENCES core_automation.suppliers(id),

  -- Alternative supplier scenario
  alternative_supplier_id uuid REFERENCES core_automation.suppliers(id),
  alternative_cost numeric(18, 2),
  alternative_delivery_date date,

  -- Partial shipment scenario
  partial_qty_available integer,
  partial_delivery_date date,

  status text DEFAULT 'planning', -- planning, approved, executed, completed

  created_at timestamptz DEFAULT now(),
  executed_at timestamptz
);

CREATE INDEX idx_delay_mitigation_po ON core_automation.delay_mitigation_playbook(po_id);

-- Quality issue documentation
CREATE TABLE core_automation.quality_issues (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  shipment_id uuid NOT NULL REFERENCES core_automation.fulfillment_shipments(id) ON DELETE CASCADE,
  supplier_id uuid NOT NULL REFERENCES core_automation.suppliers(id),

  issue_type text NOT NULL, -- 'defective_items', 'packaging_damage', 'incorrect_items', 'missing_items'

  severity text DEFAULT 'medium', -- 'critical', 'high', 'medium', 'low'

  quantity_affected integer,
  sku text,

  description text NOT NULL,
  evidence_photos text[], -- URLs

  -- Resolution
  status text DEFAULT 'open', -- open, escalated_to_supplier, claim_filed, resolved, unresolved

  resolution_requested_date date,
  resolution_method text, -- 'replacement', 'credit', 'return', 'write_off'

  created_at timestamptz DEFAULT now(),
  resolved_at timestamptz
);

CREATE INDEX idx_quality_issues_shipment ON core_automation.quality_issues(shipment_id);
