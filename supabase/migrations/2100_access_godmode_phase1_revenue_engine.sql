-- ACCESS GODMODE PHASE 1: REVENUE ENGINE (8 tables)
-- Migrations 2100-2107
-- Timeline: Production Week 1

-- Migration 2100: Core real-time access tracking
CREATE TABLE IF NOT EXISTS core.access_graph_realtime (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  user_id UUID NOT NULL,
  resource_type TEXT NOT NULL, -- 'module', 'report', 'dashboard', 'integration'
  resource_id TEXT NOT NULL,
  access_level TEXT NOT NULL, -- 'read', 'write', 'admin', 'delete'
  granted_at TIMESTAMP DEFAULT NOW(),
  granted_by UUID, -- admin user ID
  granted_reason TEXT, -- 'role', 'project', 'delegation', 'emergency'
  expires_at TIMESTAMP,
  is_active BOOLEAN DEFAULT TRUE,
  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW(),
  CONSTRAINT unique_active_access UNIQUE (tenant_id, user_id, resource_type, resource_id)
);
CREATE INDEX idx_access_graph_user ON core.access_graph_realtime(tenant_id, user_id);
CREATE INDEX idx_access_graph_resource ON core.access_graph_realtime(tenant_id, resource_type, resource_id);
CREATE INDEX idx_access_graph_active ON core.access_graph_realtime(tenant_id, is_active);

-- Migration 2101: Historical access provisioning latency
CREATE TABLE IF NOT EXISTS core.access_latency_history (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  request_id TEXT UNIQUE NOT NULL,
  user_id UUID NOT NULL,
  resource_requested TEXT NOT NULL,
  requested_at TIMESTAMP DEFAULT NOW(),
  approved_at TIMESTAMP,
  granted_at TIMESTAMP,
  latency_minutes INT, -- Time from request to actual grant
  approval_stage TEXT, -- 'pending', 'approved', 'denied', 'emergency_granted'
  approver_id UUID,
  deal_id TEXT, -- Link to CRM deal if applicable
  revenue_impact DECIMAL(15,2), -- Estimated revenue from faster access
  metadata JSONB DEFAULT '{}',
  CONSTRAINT latency_calculation CHECK (latency_minutes IS NULL OR latency_minutes >= 0)
);
CREATE INDEX idx_latency_tenant_period ON core.access_latency_history(tenant_id, requested_at DESC);
CREATE INDEX idx_latency_deal ON core.access_latency_history(tenant_id, deal_id);

-- Migration 2102: Revenue operations metrics
CREATE TABLE IF NOT EXISTS core.revenue_operations_metrics (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  metric_date DATE NOT NULL,
  department TEXT NOT NULL, -- 'sales', 'ops', 'finance', 'delivery'

  -- Access efficiency metrics
  avg_access_latency_minutes DECIMAL(10,2),
  pct_access_requests_under_2hrs DECIMAL(5,2),
  total_access_grants INT DEFAULT 0,
  emergency_grants INT DEFAULT 0,

  -- Revenue correlation
  deals_closed_count INT DEFAULT 0,
  deals_closed_value DECIMAL(15,2),
  deals_delayed_by_access INT DEFAULT 0,
  estimated_revenue_lost_from_delays DECIMAL(15,2),

  -- Efficiency
  revenue_per_hour_of_access_latency DECIMAL(15,2),
  improvement_vs_last_period DECIMAL(5,2), -- percentage

  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT NOW(),
  UNIQUE (tenant_id, metric_date, department)
);
CREATE INDEX idx_revenue_metrics_period ON core.revenue_operations_metrics(tenant_id, metric_date DESC);

-- Migration 2103: Deal access correlation
CREATE TABLE IF NOT EXISTS core.deal_access_correlation (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  deal_id TEXT NOT NULL,
  deal_stage TEXT NOT NULL, -- 'discovery', 'proposal', 'negotiation', 'closing', 'closed'

  -- Access patterns
  required_access_stack TEXT[] DEFAULT '{}', -- ['CRM', 'AR', 'GL', 'Reports']
  access_stack_granted TEXT[] DEFAULT '{}',
  access_stack_gaps TEXT[] DEFAULT '{}',

  -- Deal impact
  days_to_close INT,
  revenue_amount DECIMAL(15,2),
  delay_caused_by_access_gaps BOOLEAN DEFAULT FALSE,
  delay_days INT DEFAULT 0,

  -- Optimization
  optimal_access_stack TEXT[] DEFAULT '{}',
  predicted_improvement_days INT,

  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW(),
  UNIQUE (tenant_id, deal_id)
);
CREATE INDEX idx_deal_access_stage ON core.deal_access_correlation(tenant_id, deal_stage);

-- Migration 2104: Team velocity benchmarks (all industries)
CREATE TABLE IF NOT EXISTS core.team_velocity_benchmarks (
  id BIGSERIAL PRIMARY KEY,

  -- Identity
  industry_code TEXT NOT NULL, -- 'automotive', 'consulting', etc.
  country_code TEXT NOT NULL, -- 'US', 'DE', 'SG'
  role_type TEXT NOT NULL, -- 'sales', 'ops', 'finance'
  company_size TEXT, -- 'startup', 'mid', 'enterprise'

  -- Access pattern
  typical_access_stack TEXT[] DEFAULT '{}',
  access_stack_variation DECIMAL(5,2), -- standard deviation

  -- Velocity metrics (across top 10% teams)
  avg_deal_close_days DECIMAL(10,2),
  pct_deals_under_30_days DECIMAL(5,2),
  revenue_per_team_member DECIMAL(15,2),

  -- Benchmarks
  peer_count INT, -- How many teams we're benchmarking against
  your_vs_peer_percentile DECIMAL(5,2), -- Where your company ranks (0-100)
  improvement_potential_pct DECIMAL(5,2), -- How much faster if matched benchmarks

  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW(),
  UNIQUE (industry_code, country_code, role_type, company_size)
);
CREATE INDEX idx_benchmarks_lookup ON core.team_velocity_benchmarks(industry_code, country_code, role_type);

-- Migration 2105: Access usage patterns and anomalies
CREATE TABLE IF NOT EXISTS core.access_usage_patterns (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  user_id UUID NOT NULL,

  -- Normal pattern
  normal_access_hours TEXT DEFAULT '09:00-18:00', -- UTC
  normal_days_of_week TEXT DEFAULT 'Mon-Fri',
  normal_resources_accessed TEXT[] DEFAULT '{}',
  normal_frequency_per_day INT DEFAULT 50,

  -- Current activity
  last_access_at TIMESTAMP,
  today_access_count INT DEFAULT 0,
  today_resources_accessed TEXT[] DEFAULT '{}',

  -- Anomaly detection
  is_anomalous BOOLEAN DEFAULT FALSE,
  anomaly_type TEXT, -- 'off_hours', 'mass_export', 'privilege_escalation', 'bulk_access'
  anomaly_score DECIMAL(5,2), -- 0-100 (risk level)
  anomaly_detected_at TIMESTAMP,
  anomaly_resolved_at TIMESTAMP,
  anomaly_action_taken TEXT, -- 'flagged', 'restricted', 'approved', 'escalated'

  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW(),
  UNIQUE (tenant_id, user_id)
);
CREATE INDEX idx_usage_anomalous ON core.access_usage_patterns(tenant_id, is_anomalous);
CREATE INDEX idx_usage_user ON core.access_usage_patterns(tenant_id, user_id);

-- Migration 2106: Revenue forecast model (ML predictions)
CREATE TABLE IF NOT EXISTS core.revenue_forecast_model (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  -- Forecast metadata
  forecast_date DATE NOT NULL,
  forecast_period TEXT NOT NULL, -- '30days', '90days', '1year'

  -- Input features
  current_access_latency_minutes DECIMAL(10,2),
  pct_team_with_optimal_access DECIMAL(5,2),
  deal_pipeline_count INT,
  deal_pipeline_value DECIMAL(15,2),

  -- Forecast outputs
  predicted_revenue DECIMAL(15,2),
  confidence_level DECIMAL(5,2), -- 0-1

  -- Optimization suggestions
  suggested_improvements TEXT[] DEFAULT '{}',
  potential_revenue_uplift DECIMAL(15,2), -- If recommendations applied

  model_version TEXT DEFAULT 'v1.0',
  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT NOW(),
  UNIQUE (tenant_id, forecast_date, forecast_period)
);
CREATE INDEX idx_forecast_period ON core.revenue_forecast_model(tenant_id, forecast_period, forecast_date DESC);

-- Migration 2107: Deal stage access map
CREATE TABLE IF NOT EXISTS core.deal_stage_access_map (
  id BIGSERIAL PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  -- Deal context
  industry_code TEXT NOT NULL,
  country_code TEXT NOT NULL,
  deal_stage TEXT NOT NULL, -- 'discovery', 'proposal', 'negotiation', 'closing', 'closed'

  -- Access requirements
  required_modules TEXT[] DEFAULT '{}',
  required_reports TEXT[] DEFAULT '{}',
  required_integrations TEXT[] DEFAULT '{}',

  -- Optimization
  recommended_access_stack TEXT[] DEFAULT '{}',
  estimated_time_in_stage_days DECIMAL(10,2),
  common_delays TEXT[] DEFAULT '{}',

  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW(),
  UNIQUE (tenant_id, industry_code, country_code, deal_stage)
);
CREATE INDEX idx_deal_stage_map ON core.deal_stage_access_map(tenant_id, industry_code, deal_stage);

-- Enable RLS on all Phase 1 tables
ALTER TABLE core.access_graph_realtime ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.access_latency_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.revenue_operations_metrics ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.deal_access_correlation ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.team_velocity_benchmarks ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.access_usage_patterns ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.revenue_forecast_model ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.deal_stage_access_map ENABLE ROW LEVEL SECURITY;

-- RLS Policies
CREATE POLICY phase1_access_rls ON core.access_graph_realtime FOR ALL USING (
  tenant_id = auth.uid()::UUID OR EXISTS (
    SELECT 1 FROM core.user_roles WHERE user_id = auth.uid() AND role = 'admin'
  )
);

GRANT SELECT, INSERT, UPDATE ON core.access_graph_realtime TO authenticated;
GRANT SELECT, INSERT ON core.access_latency_history TO authenticated;
GRANT SELECT ON core.revenue_operations_metrics TO authenticated;
GRANT SELECT ON core.deal_access_correlation TO authenticated;
GRANT SELECT ON core.team_velocity_benchmarks TO authenticated;
GRANT SELECT, UPDATE ON core.access_usage_patterns TO authenticated;
GRANT SELECT ON core.revenue_forecast_model TO authenticated;
GRANT SELECT ON core.deal_stage_access_map TO authenticated;
