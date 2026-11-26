-- Migration 1834: Phase 5 Monitoring & Health Tracking
-- Creates monitoring tables and functions for all 5 phases operational health
-- Part of Phase 5: Deployment Orchestration & Market Disruption

-- Phase Health Metrics Table (Real-time monitoring)
CREATE TABLE IF NOT EXISTS public.phase_health_metrics (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),

  -- Phase Reference
  phase INT NOT NULL, -- 1-5
  phase_name VARCHAR(100),

  -- Health Indicators
  network_intelligence_accuracy NUMERIC(5,2), -- 0-100%
  autonomous_agents_success_rate NUMERIC(5,2), -- 0-100%
  arbitrage_routing_avg_savings NUMERIC(15,2), -- Avg savings per transaction
  insurance_cert_validity_rate NUMERIC(5,2), -- % of issued certs still valid
  system_uptime_percent NUMERIC(5,2), -- 99.95%+ target

  -- Performance
  api_response_time_p99_ms NUMERIC(10,2), -- 99th percentile response time
  api_response_time_p95_ms NUMERIC(10,2), -- 95th percentile response time
  average_response_time_ms NUMERIC(10,2),
  error_rate_percent NUMERIC(5,2), -- Errors / total requests

  -- Load & Capacity
  requests_per_second INT,
  concurrent_users INT,
  database_cpu_percent NUMERIC(5,2),
  database_memory_percent NUMERIC(5,2),
  cache_hit_rate_percent NUMERIC(5,2),

  -- Data Quality
  data_staleness_seconds INT, -- How old is the data?
  replication_lag_seconds INT, -- Database replication lag

  -- Alerts
  critical_alerts INT DEFAULT 0,
  warning_alerts INT DEFAULT 0,

  -- Status
  status VARCHAR(20), -- "healthy", "degraded", "critical"
  last_check_timestamp TIMESTAMP,

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

-- SLO Tracking Table
CREATE TABLE IF NOT EXISTS public.slo_tracking (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),

  -- SLO Definition
  slo_name VARCHAR(100) NOT NULL UNIQUE,
  phase INT, -- Which phase (1-5)
  metric_type VARCHAR(50), -- "uptime", "latency", "accuracy", "cost", "revenue"

  -- Target
  target_value NUMERIC(10,2) NOT NULL,
  target_unit VARCHAR(50), -- "percent", "ms", "dollars", etc.

  -- Current Performance
  current_value NUMERIC(10,2),
  current_period_start TIMESTAMP,
  current_period_end TIMESTAMP,

  -- Tracking
  is_met BOOLEAN,
  error_budget_remaining_percent NUMERIC(5,2), -- How much we can still fail and hit SLO
  error_budget_consumed_percent NUMERIC(5,2),

  -- Details
  description TEXT,
  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

-- Automation Rules Table (Auto-escalation and auto-remediation)
CREATE TABLE IF NOT EXISTS public.automation_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),

  -- Rule Definition
  rule_name VARCHAR(100) NOT NULL,
  rule_type VARCHAR(50), -- "alert", "escalate", "auto_fix", "notify"

  -- Trigger Condition
  metric_name VARCHAR(100), -- What metric triggers this?
  threshold_value NUMERIC(15,2),
  condition_operator VARCHAR(10), -- "<", ">", "=", "between"

  -- Action
  action_type VARCHAR(50), -- "send_alert", "page_oncall", "execute_fix", "rollback"
  action_target VARCHAR(100), -- Who/what to alert
  action_details JSONB, -- Custom action configuration

  -- Activation
  is_active BOOLEAN DEFAULT true,
  phase_applicable INT ARRAY, -- Which phases this applies to

  -- Execution History
  last_triggered TIMESTAMP,
  times_triggered INT DEFAULT 0,

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

-- Phase Orchestration Status
CREATE TABLE IF NOT EXISTS public.phase_orchestration_status (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),

  -- Orchestration State
  current_phase INT, -- Currently deploying phase
  orchestration_status VARCHAR(50), -- "not_started", "running", "paused", "completed", "failed"

  -- Progress
  phases_completed JSONB, -- {1: completed_at, 2: completed_at, ...}
  phases_in_progress JSONB, -- {3: started_at, ...}
  phases_pending INT ARRAY, -- [4, 5]

  -- Timing
  orchestration_start TIMESTAMP,
  estimated_completion TIMESTAMP,
  actual_completion TIMESTAMP,

  -- Details
  current_step VARCHAR(200),
  progress_percent NUMERIC(5,2), -- 0-100%

  -- Failure Handling
  failure_phase INT, -- Which phase failed (if any)
  failure_reason TEXT,
  rollback_in_progress BOOLEAN DEFAULT false,

  -- Logs
  orchestration_logs TEXT,

  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

-- Indexes for Performance
CREATE INDEX idx_phase_health_phase ON public.phase_health_metrics(phase);
CREATE INDEX idx_phase_health_status ON public.phase_health_metrics(status);
CREATE INDEX idx_phase_health_updated ON public.phase_health_metrics(updated_at DESC);

CREATE INDEX idx_slo_tracking_phase ON public.slo_tracking(phase);
CREATE INDEX idx_slo_tracking_met ON public.slo_tracking(is_met);
CREATE INDEX idx_slo_tracking_updated ON public.slo_tracking(updated_at DESC);

CREATE INDEX idx_automation_rules_active ON public.automation_rules(is_active);
CREATE INDEX idx_automation_rules_metric ON public.automation_rules(metric_name);

-- Enable RLS
ALTER TABLE public.phase_health_metrics ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.slo_tracking ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.automation_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.phase_orchestration_status ENABLE ROW LEVEL SECURITY;

-- RLS Policies - phase_health_metrics
CREATE POLICY "phase_health_read" ON public.phase_health_metrics
  FOR SELECT USING (TRUE);
CREATE POLICY "phase_health_write" ON public.phase_health_metrics
  FOR ALL USING (auth.jwt() ->> 'role' = 'admin');

-- RLS Policies - slo_tracking
CREATE POLICY "slo_read" ON public.slo_tracking
  FOR SELECT USING (TRUE);
CREATE POLICY "slo_write" ON public.slo_tracking
  FOR ALL USING (auth.jwt() ->> 'role' = 'admin');

-- RLS Policies - automation_rules
CREATE POLICY "automation_rules_read" ON public.automation_rules
  FOR SELECT USING (TRUE);
CREATE POLICY "automation_rules_write" ON public.automation_rules
  FOR ALL USING (auth.jwt() ->> 'role' = 'admin');

-- RLS Policies - phase_orchestration_status
CREATE POLICY "orchestration_read" ON public.phase_orchestration_status
  FOR SELECT USING (TRUE);
CREATE POLICY "orchestration_write" ON public.phase_orchestration_status
  FOR ALL USING (auth.jwt() ->> 'role' = 'admin');

-- Grant permissions
GRANT SELECT ON public.phase_health_metrics TO authenticated;
GRANT SELECT ON public.slo_tracking TO authenticated;
GRANT SELECT ON public.automation_rules TO authenticated;
GRANT SELECT ON public.phase_orchestration_status TO authenticated;

-- Seed Initial SLOs
INSERT INTO public.slo_tracking
(slo_name, phase, metric_type, target_value, target_unit, description)
VALUES
  ('network_intelligence_uptime', 1, 'uptime', 99.95, 'percent', 'Network Intelligence API 99.95% uptime'),
  ('network_accuracy_target', 1, 'accuracy', 90, 'percent', 'Network pattern accuracy 90%+'),

  ('agent_success_rate', 2, 'accuracy', 95, 'percent', 'Autonomous agent success rate 95%+'),
  ('agent_latency_p99', 2, 'latency', 100, 'ms', 'Agent API p99 latency <100ms'),

  ('arbitrage_routing_uptime', 3, 'uptime', 99.95, 'percent', 'Arbitrage routing 99.95% uptime'),
  ('arbitrage_min_savings', 3, 'revenue', 5000, 'dollars', 'Average savings per transaction $5K+'),

  ('insurance_cert_validity', 4, 'accuracy', 99.5, 'percent', 'Insurance certificates 99.5% valid'),

  ('deployment_success_rate', 5, 'accuracy', 100, 'percent', 'All 5 phases deploy successfully'),
  ('market_metrics_accuracy', 5, 'accuracy', 95, 'percent', 'Market disruption metrics 95%+ accurate');

-- Seed Automation Rules
INSERT INTO public.automation_rules
(rule_name, rule_type, metric_name, threshold_value, condition_operator, action_type, action_target, is_active, phase_applicable)
VALUES
  ('Network accuracy drop alert', 'alert', 'network_intelligence_accuracy', 90, '<', 'send_alert', 'engineering_team', true, '{1}'),
  ('Agent success rate critical', 'escalate', 'autonomous_agents_success_rate', 95, '<', 'page_oncall', 'oncall_engineer', true, '{2}'),
  ('Arbitrage savings minimum', 'alert', 'arbitrage_routing_avg_savings', 5000, '<', 'send_alert', 'product_team', true, '{3}'),
  ('Certificate validity drop', 'alert', 'insurance_cert_validity_rate', 99.5, '<', 'send_alert', 'compliance_team', true, '{4}'),
  ('API latency high', 'auto_fix', 'api_response_time_p99_ms', 100, '>', 'execute_fix', 'scale_database', true, '{1,2,3,4,5}');

-- Initialize Phase Orchestration
INSERT INTO public.phase_orchestration_status
(current_phase, orchestration_status, phases_pending, progress_percent)
VALUES
  (1, 'not_started', '{2,3,4,5}', 0);
