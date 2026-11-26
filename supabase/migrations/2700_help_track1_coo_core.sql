-- HELP GODMODE TRACK 1: AI Chief Operating Officer (Migrations 2700-2712)
-- Production-level autonomous profit engine
-- Creates operational audit tables, revenue leak detection, profit recommendations

CREATE SCHEMA IF NOT EXISTS help_coo;

-- Core operational health audit table
CREATE TABLE help_coo.operational_audits (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,
  audit_date TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  audit_type TEXT CHECK (audit_type IN ('full_scan', 'module_audit', 'integration_check', 'data_quality')),

  -- Audit results (jsonb for flexibility across modules)
  accounting_health JSONB DEFAULT '{}',
  hr_health JSONB DEFAULT '{}',
  supply_chain_health JSONB DEFAULT '{}',
  sales_health JSONB DEFAULT '{}',
  marketing_health JSONB DEFAULT '{}',
  integration_health JSONB DEFAULT '{}',

  -- Overall health score (0-100)
  health_score INT DEFAULT 0,
  health_status TEXT CHECK (health_status IN ('critical', 'warning', 'healthy', 'optimized')),

  -- Telemetry snapshot
  total_records_scanned INT DEFAULT 0,
  data_quality_score DECIMAL(5,2) DEFAULT 0,
  workflow_efficiency_score DECIMAL(5,2) DEFAULT 0,
  compliance_readiness_score DECIMAL(5,2) DEFAULT 0,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),

  CONSTRAINT valid_scores CHECK (
    health_score >= 0 AND health_score <= 100 AND
    data_quality_score >= 0 AND data_quality_score <= 100 AND
    workflow_efficiency_score >= 0 AND workflow_efficiency_score <= 100 AND
    compliance_readiness_score >= 0 AND compliance_readiness_score <= 100
  )
);

CREATE INDEX idx_operational_audits_tenant ON help_coo.operational_audits(tenant_id, audit_date DESC);
CREATE INDEX idx_operational_audits_company ON help_coo.operational_audits(company_id, audit_date DESC);
CREATE INDEX idx_operational_audits_status ON help_coo.operational_audits(health_status);

-- Revenue leak detection table
CREATE TABLE help_coo.revenue_leaks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  audit_id UUID NOT NULL REFERENCES help_coo.operational_audits(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Leak classification
  leak_type TEXT NOT NULL CHECK (leak_type IN (
    'invoice_delays', 'bad_payment_terms', 'forgotten_discounts',
    'payroll_errors', 'compliance_misclass', 'overtime_missed',
    'inventory_waste', 'supplier_spend_drift',
    'pipeline_stalls', 'lost_followups', 'underpriced_deals',
    'ad_spend_waste', 'low_conversion_flow'
  )),
  module TEXT NOT NULL CHECK (module IN (
    'accounting', 'hr', 'supply_chain', 'sales', 'marketing', 'other'
  )),

  -- Leak magnitude
  estimated_monthly_loss DECIMAL(15,2) NOT NULL,
  confidence_score DECIMAL(5,2) NOT NULL CHECK (confidence_score >= 0 AND confidence_score <= 100),

  -- Leak details
  description TEXT,
  root_cause TEXT,
  affected_records INT DEFAULT 0,

  -- Detection metadata
  detection_method TEXT,
  anomaly_signature JSONB DEFAULT '{}',

  status TEXT DEFAULT 'detected' CHECK (status IN ('detected', 'investigating', 'recommended', 'fixing', 'fixed')),

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_revenue_leaks_audit ON help_coo.revenue_leaks(audit_id);
CREATE INDEX idx_revenue_leaks_tenant ON help_coo.revenue_leaks(tenant_id, created_at DESC);
CREATE INDEX idx_revenue_leaks_status ON help_coo.revenue_leaks(status);
CREATE INDEX idx_revenue_leaks_loss ON help_coo.revenue_leaks(estimated_monthly_loss DESC);

-- Profit recommendations table (AI-generated fixes)
CREATE TABLE help_coo.profit_recommendations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  leak_id UUID NOT NULL REFERENCES help_coo.revenue_leaks(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Recommendation details
  recommendation_type TEXT NOT NULL,
  priority INT CHECK (priority >= 1 AND priority <= 5),
  estimated_impact DECIMAL(15,2) NOT NULL, -- Monthly revenue/cost impact
  implementation_complexity TEXT CHECK (implementation_complexity IN ('trivial', 'simple', 'moderate', 'complex')),

  -- AI-generated fix plan
  fix_plan JSONB NOT NULL, -- { steps: [], workflows_to_change: [], settings: [] }
  estimated_implementation_hours DECIMAL(5,2) DEFAULT 0,

  -- Execution readiness
  can_auto_execute BOOLEAN DEFAULT FALSE,
  auto_execution_risk TEXT CHECK (auto_execution_risk IN ('none', 'low', 'medium', 'high', 'critical')),

  -- Recommendation metadata
  generated_by TEXT DEFAULT 'help_coo_ai',
  confidence_score DECIMAL(5,2) CHECK (confidence_score >= 0 AND confidence_score <= 100),

  -- Status tracking
  status TEXT DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected', 'in_progress', 'completed', 'failed')),
  approval_date TIMESTAMP WITH TIME ZONE,
  implementation_start TIMESTAMP WITH TIME ZONE,
  implementation_end TIMESTAMP WITH TIME ZONE,

  -- Results
  actual_impact DECIMAL(15,2),
  implementation_notes TEXT,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_profit_recommendations_leak ON help_coo.profit_recommendations(leak_id);
CREATE INDEX idx_profit_recommendations_tenant ON help_coo.profit_recommendations(tenant_id, created_at DESC);
CREATE INDEX idx_profit_recommendations_status ON help_coo.profit_recommendations(status);
CREATE INDEX idx_profit_recommendations_impact ON help_coo.profit_recommendations(estimated_impact DESC);

-- Audit results & execution history
CREATE TABLE help_coo.audit_execution_history (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  audit_id UUID NOT NULL REFERENCES help_coo.operational_audits(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,
  recommendation_id UUID REFERENCES help_coo.profit_recommendations(id),

  -- Execution details
  action_type TEXT NOT NULL CHECK (action_type IN ('auto_fix', 'user_approval', 'manual_fix', 'investigation')),
  action_status TEXT NOT NULL CHECK (action_status IN ('pending', 'in_progress', 'completed', 'failed', 'rolled_back')),

  -- Before/after metrics
  metric_before JSONB DEFAULT '{}',
  metric_after JSONB DEFAULT '{}',
  impact_verified BOOLEAN DEFAULT FALSE,

  -- Logs
  execution_logs TEXT,
  error_message TEXT,

  executed_at TIMESTAMP WITH TIME ZONE,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_audit_execution_tenant ON help_coo.audit_execution_history(tenant_id, executed_at DESC);
CREATE INDEX idx_audit_execution_status ON help_coo.audit_execution_history(action_status);

-- Revenue impact tracking for dashboard
CREATE TABLE help_coo.revenue_impact_summary (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Monthly tracking
  year_month DATE NOT NULL,

  -- Totals
  total_leaks_detected INT DEFAULT 0,
  total_estimated_loss DECIMAL(15,2) DEFAULT 0,
  total_recommendations INT DEFAULT 0,

  -- Execution results
  total_fixes_implemented INT DEFAULT 0,
  total_verified_impact DECIMAL(15,2) DEFAULT 0,

  -- Performance metrics
  average_fix_time_hours DECIMAL(5,2) DEFAULT 0,
  success_rate DECIMAL(5,2) DEFAULT 0,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),

  UNIQUE(tenant_id, company_id, year_month)
);

CREATE INDEX idx_revenue_impact_summary_tenant ON help_coo.revenue_impact_summary(tenant_id, year_month DESC);

-- Grants for authenticated users
GRANT SELECT, INSERT ON help_coo.operational_audits TO authenticated;
GRANT SELECT, INSERT ON help_coo.revenue_leaks TO authenticated;
GRANT SELECT, INSERT, UPDATE ON help_coo.profit_recommendations TO authenticated;
GRANT SELECT, INSERT ON help_coo.audit_execution_history TO authenticated;
GRANT SELECT ON help_coo.revenue_impact_summary TO authenticated;

-- RLS policies
ALTER TABLE help_coo.operational_audits ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Users see own tenant audits" ON help_coo.operational_audits
  FOR SELECT USING (tenant_id = auth.uid());
CREATE POLICY "Users insert own audits" ON help_coo.operational_audits
  FOR INSERT WITH CHECK (tenant_id = auth.uid());

ALTER TABLE help_coo.revenue_leaks ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Users see own leaks" ON help_coo.revenue_leaks
  FOR SELECT USING (tenant_id = auth.uid());

ALTER TABLE help_coo.profit_recommendations ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Users see own recommendations" ON help_coo.profit_recommendations
  FOR SELECT USING (tenant_id = auth.uid());
CREATE POLICY "Users update own recommendations" ON help_coo.profit_recommendations
  FOR UPDATE USING (tenant_id = auth.uid());

ALTER TABLE help_coo.audit_execution_history ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Users see own execution history" ON help_coo.audit_execution_history
  FOR SELECT USING (tenant_id = auth.uid());

ALTER TABLE help_coo.revenue_impact_summary ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Users see own impact summary" ON help_coo.revenue_impact_summary
  FOR SELECT USING (tenant_id = auth.uid());
