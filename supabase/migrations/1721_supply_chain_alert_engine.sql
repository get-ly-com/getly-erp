-- Phase 4: Supply Chain Alert Engine
-- Rules-based alert system for 30/60/90-day early warnings

CREATE TABLE supply_chain.alert_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  network_id uuid NOT NULL REFERENCES supply_chain.networks(id) ON DELETE CASCADE,

  -- Rule definition
  rule_name text NOT NULL,
  description text,
  rule_type text NOT NULL CHECK (rule_type IN (
    'price_spike',
    'bankruptcy_risk',
    'tariff_change',
    'port_delay',
    'currency_move',
    'geopolitical',
    'health_decline',
    'capacity_risk'
  )),

  -- Trigger conditions
  trigger_condition jsonb NOT NULL, -- e.g., {"metric": "price_change", "operator": ">", "threshold": 15}
  time_horizon_days integer NOT NULL CHECK (time_horizon_days IN (30, 60, 90)),

  -- Alert config
  alert_severity text NOT NULL DEFAULT 'medium' CHECK (alert_severity IN ('low', 'medium', 'high', 'critical')),
  is_enabled boolean NOT NULL DEFAULT true,

  -- Notification settings
  notify_on_trigger boolean NOT NULL DEFAULT true,
  webhook_url text,
  notify_channels jsonb DEFAULT '{"email": true, "dashboard": true}'::jsonb,

  -- Recipients
  recipient_emails text[],

  -- Thresholds
  min_confidence_percent integer DEFAULT 50,
  min_node_count integer DEFAULT 1,

  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE
);

CREATE INDEX idx_alert_rules_network ON supply_chain.alert_rules(network_id);
CREATE INDEX idx_alert_rules_type ON supply_chain.alert_rules(rule_type);
CREATE INDEX idx_alert_rules_enabled ON supply_chain.alert_rules(is_enabled);
CREATE INDEX idx_alert_rules_horizon ON supply_chain.alert_rules(time_horizon_days);
CREATE INDEX idx_alert_rules_tenant ON supply_chain.alert_rules(tenant_id);

-- Alert history
CREATE TABLE supply_chain.alert_history (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  network_id uuid NOT NULL REFERENCES supply_chain.networks(id) ON DELETE CASCADE,
  rule_id uuid NOT NULL REFERENCES supply_chain.alert_rules(id) ON DELETE CASCADE,
  risk_signal_id uuid REFERENCES supply_chain.risk_signals(id) ON DELETE SET NULL,

  -- Alert details
  alert_type text NOT NULL,
  time_horizon text NOT NULL CHECK (time_horizon IN ('30d', '60d', '90d')),
  severity text NOT NULL CHECK (severity IN ('low', 'medium', 'high', 'critical')),

  -- What triggered it
  trigger_metric text,
  trigger_value numeric,
  trigger_threshold numeric,

  -- Context
  affected_nodes uuid[],
  affected_products text[],
  estimated_impact_value numeric,

  -- Alert state
  status text NOT NULL DEFAULT 'new' CHECK (status IN ('new', 'acknowledged', 'resolved', 'dismissed')),
  acknowledged_at timestamptz,
  resolved_at timestamptz,

  -- Message
  alert_message text NOT NULL,
  recommendation text,

  -- Delivery
  sent_at timestamptz NOT NULL DEFAULT now(),
  read_at timestamptz,

  metadata jsonb DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE
);

CREATE INDEX idx_alert_history_network ON supply_chain.alert_history(network_id);
CREATE INDEX idx_alert_history_rule ON supply_chain.alert_history(rule_id);
CREATE INDEX idx_alert_history_status ON supply_chain.alert_history(status);
CREATE INDEX idx_alert_history_severity ON supply_chain.alert_history(severity);
CREATE INDEX idx_alert_history_created ON supply_chain.alert_history(created_at DESC);
CREATE INDEX idx_alert_history_time_horizon ON supply_chain.alert_history(time_horizon);
CREATE INDEX idx_alert_history_tenant ON supply_chain.alert_history(tenant_id);

-- Alert acknowledgement audit trail
CREATE TABLE supply_chain.alert_acknowledgements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  alert_id uuid NOT NULL REFERENCES supply_chain.alert_history(id) ON DELETE CASCADE,

  acknowledged_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  acknowledged_at timestamptz NOT NULL DEFAULT now(),

  action_taken text,
  resolution_plan text,

  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_acknowledgements_alert ON supply_chain.alert_acknowledgements(alert_id);
CREATE INDEX idx_acknowledgements_user ON supply_chain.alert_acknowledgements(acknowledged_by);
CREATE INDEX idx_acknowledgements_date ON supply_chain.alert_acknowledgements(acknowledged_at DESC);

-- Grant access
GRANT SELECT, INSERT, UPDATE ON supply_chain.alert_rules TO authenticated;
GRANT SELECT, INSERT, UPDATE ON supply_chain.alert_history TO authenticated;
GRANT SELECT, INSERT, UPDATE ON supply_chain.alert_acknowledgements TO authenticated;
