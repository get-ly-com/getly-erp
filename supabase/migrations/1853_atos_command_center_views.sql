-- ATOS Phase 1: Command Center Views & Analytics
-- Migration 1853: Summarized daily views for mobile dashboard

CREATE TABLE IF NOT EXISTS core.atos_command_center_views (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES core.companies(id) ON DELETE CASCADE,

  view_date date NOT NULL DEFAULT CURRENT_DATE,

  -- Decision Counts by Category
  finance_decisions_count int DEFAULT 0,
  finance_decisions_value numeric(15,2) DEFAULT 0,
  finance_auto_executed int DEFAULT 0,
  finance_failed int DEFAULT 0,

  operations_decisions_count int DEFAULT 0,
  operations_assignments_count int DEFAULT 0,
  operations_routes_optimized int DEFAULT 0,
  operations_efficiency_improvement_percent numeric(5,2) DEFAULT 0,

  hr_decisions_count int DEFAULT 0,
  hr_hires_approved int DEFAULT 0,
  hr_schedule_optimizations int DEFAULT 0,

  compliance_decisions_count int DEFAULT 0,
  compliance_filings_submitted int DEFAULT 0,
  compliance_issues_resolved int DEFAULT 0,

  marketing_decisions_count int DEFAULT 0,
  marketing_campaigns_sent int DEFAULT 0,
  marketing_leads_generated int DEFAULT 0,

  supply_chain_decisions_count int DEFAULT 0,
  supply_chain_orders_optimized int DEFAULT 0,

  -- Summary Totals
  total_decisions int DEFAULT 0,
  total_auto_executed int DEFAULT 0,
  total_pending_approval int DEFAULT 0,
  total_failed int DEFAULT 0,
  total_owner_overrides int DEFAULT 0,

  -- Business Impact
  total_revenue_generated numeric(15,2) DEFAULT 0,
  total_cost_saved numeric(15,2) DEFAULT 0,
  total_time_saved_hours numeric(10,2) DEFAULT 0,

  -- Quality Metrics
  average_confidence_score numeric(3,2) DEFAULT 0,
  success_rate_percent numeric(5,2) DEFAULT 0,

  -- Metadata
  created_at timestamp WITH TIME ZONE DEFAULT now(),
  updated_at timestamp WITH TIME ZONE DEFAULT now(),

  UNIQUE(tenant_id, view_date)
);

CREATE INDEX IF NOT EXISTS idx_command_center_tenant_date
  ON core.atos_command_center_views(tenant_id, view_date DESC);

ALTER TABLE core.atos_command_center_views ENABLE ROW LEVEL SECURITY;

CREATE POLICY command_center_tenant_isolation
  ON core.atos_command_center_views
  FOR ALL
  USING (tenant_id = auth.jwt_claim('tenant_id')::uuid);

COMMENT ON TABLE core.atos_command_center_views IS 'ATOS command center daily summary: What ATOS did for you today, by category.';


-- Owner Preferences & Configuration
CREATE TABLE IF NOT EXISTS core.atos_owner_preferences (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES core.companies(id) ON DELETE CASCADE,

  -- Auto-Execution Settings by Category
  auto_execute_finance bool DEFAULT false,
  auto_execute_finance_max_amount numeric(15,2) DEFAULT 5000,

  auto_execute_operations bool DEFAULT true,
  auto_execute_operations_emergency_only bool DEFAULT false,

  auto_execute_hr bool DEFAULT false,
  auto_execute_hr_max_salary numeric(15,2) DEFAULT 50000,

  auto_execute_compliance bool DEFAULT false, -- NEVER auto-execute compliance

  auto_execute_marketing bool DEFAULT true,
  auto_execute_marketing_max_spend numeric(15,2) DEFAULT 1000,

  auto_execute_supply_chain bool DEFAULT true,
  auto_execute_supply_chain_max_order numeric(15,2) DEFAULT 25000,

  -- Confidence Thresholds
  override_confidence_threshold_finance numeric(3,2) DEFAULT 0.90,
  override_confidence_threshold_operations numeric(3,2) DEFAULT 0.85,
  override_confidence_threshold_hr numeric(3,2) DEFAULT 0.95,

  -- Notifications
  notify_on_all_decisions bool DEFAULT false,
  notify_on_all_decisions_channel text DEFAULT 'in_app',

  notify_on_failed_decisions bool DEFAULT true,
  notify_on_failed_decisions_channel text DEFAULT 'mobile_push',

  notify_on_high_value_decisions bool DEFAULT true,
  high_value_threshold numeric(15,2) DEFAULT 10000,
  high_value_notification_channel text DEFAULT 'email_and_push',

  notify_on_overrides bool DEFAULT true,

  -- Summary Preferences
  daily_summary bool DEFAULT true,
  daily_summary_time text DEFAULT '08:00:00', -- Time to send

  weekly_summary bool DEFAULT true,
  weekly_summary_day text DEFAULT 'monday',
  weekly_summary_time text DEFAULT '09:00:00',

  monthly_summary bool DEFAULT true,

  -- Reporting & AI Transparency
  explain_all_decisions bool DEFAULT true,
  show_confidence_scores bool DEFAULT true,
  show_alternative_options bool DEFAULT false,
  show_reasoning_chain bool DEFAULT false,

  -- Data & Privacy
  data_retention_days int DEFAULT 90,
  export_decisions_to_csv bool DEFAULT false,

  created_at timestamp WITH TIME ZONE DEFAULT now(),
  updated_at timestamp WITH TIME ZONE DEFAULT now(),

  UNIQUE(tenant_id)
);

CREATE INDEX IF NOT EXISTS idx_owner_prefs_tenant
  ON core.atos_owner_preferences(tenant_id);

ALTER TABLE core.atos_owner_preferences ENABLE ROW LEVEL SECURITY;

CREATE POLICY owner_prefs_tenant_isolation
  ON core.atos_owner_preferences
  FOR ALL
  USING (tenant_id = auth.jwt_claim('tenant_id')::uuid);

COMMENT ON TABLE core.atos_owner_preferences IS 'ATOS configuration: Owner preferences for auto-execution, notifications, and AI behavior.';

-- Seed default preferences for all companies
INSERT INTO core.atos_owner_preferences (tenant_id)
SELECT id FROM core.companies
WHERE id NOT IN (SELECT tenant_id FROM core.atos_owner_preferences)
  AND deleted_at IS NULL
ON CONFLICT DO NOTHING;
