-- GODMODE ABOS PHASE 1: AUTONOMOUS REVENUE ORCHESTRATION (2000-2050)
-- Core autonomous decision engine + execution layer
-- Production-ready, multi-tenant, with audit trail

CREATE SCHEMA IF NOT EXISTS abos;

-- ============================================================================
-- PHASE 1: AUTONOMOUS REVENUE ORCHESTRATION
-- ============================================================================

-- Main orchestration engine: tracks all autonomous decisions
CREATE TABLE abos.revenue_orchestration_decisions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  decision_id TEXT NOT NULL UNIQUE, -- e.g., "RO-2026-11-26-001"
  decision_type VARCHAR NOT NULL, -- 'inventory_reduction', 'pricing_change', 'marketing_shift', 'crew_reallocation', 'vendor_renegotiation'

  -- Decision context
  module_sources TEXT[] NOT NULL, -- ['supply_chain', 'sales', 'tax_os', 'field_service', 'marketing']
  predicted_cash_impact NUMERIC NOT NULL, -- dollars
  predicted_arr_impact NUMERIC NOT NULL, -- annual recurring revenue
  risk_score NUMERIC NOT NULL, -- 0-10, higher = riskier
  confidence_score NUMERIC NOT NULL, -- 0-100, ML confidence

  -- Decision state
  status VARCHAR NOT NULL DEFAULT 'pending', -- pending, approved, executing, completed, failed
  approval_timestamp TIMESTAMP,
  approval_by UUID REFERENCES auth.users(id),

  -- Execution tracking
  execution_start TIMESTAMP,
  execution_end TIMESTAMP,
  execution_logs JSONB DEFAULT '{}'::jsonb,

  -- Outcomes
  actual_cash_impact NUMERIC,
  actual_arr_impact NUMERIC,
  actual_outcome JSONB,

  -- Metadata
  reasoning_chain JSONB NOT NULL, -- ML reasoning steps (explainable AI)
  peer_benchmark_comparison JSONB, -- how this compares to peer averages
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_revenue_orch_tenant ON abos.revenue_orchestration_decisions(tenant_id);
CREATE INDEX idx_revenue_orch_status ON abos.revenue_orchestration_decisions(status);
CREATE INDEX idx_revenue_orch_created ON abos.revenue_orchestration_decisions(created_at DESC);

-- Autonomous recommendation queue (from ML engines)
CREATE TABLE abos.autonomous_recommendations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  recommendation_type VARCHAR NOT NULL, -- 'revenue_optimization', 'cost_reduction', 'risk_mitigation'

  title TEXT NOT NULL,
  description TEXT NOT NULL,

  -- Business impact
  estimated_impact JSONB NOT NULL, -- {cash: 50000, arr: 120000, risk: 2}
  timeline_days INT NOT NULL,

  -- Execution details
  actions JSONB NOT NULL, -- [{module: 'supply_chain', action: 'reduce_inventory', params: {...}}]
  auto_executable BOOLEAN DEFAULT false, -- Can system execute without approval?

  -- Approval tracking
  status VARCHAR DEFAULT 'pending', -- pending, approved, declined, executing
  approved_at TIMESTAMP,
  declined_reason TEXT,

  created_at TIMESTAMP DEFAULT now(),
  priority INT DEFAULT 0 -- 0=low, 1=medium, 2=high
);

CREATE INDEX idx_autonomous_recs_tenant ON abos.autonomous_recommendations(tenant_id);
CREATE INDEX idx_autonomous_recs_status ON abos.autonomous_recommendations(status);

-- Revenue stacking opportunities (all moves ranked by impact)
CREATE TABLE abos.revenue_stacking_opportunities (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  opportunity_rank INT NOT NULL, -- 1 = highest impact
  opportunity_name TEXT NOT NULL, -- "Supply chain optimization + crew redeployment"

  -- Business impact
  cash_impact NUMERIC NOT NULL,
  arr_impact NUMERIC NOT NULL,
  risk_score NUMERIC, -- 0-10
  implementation_days INT,

  -- Components (which actions make up this opportunity)
  component_decisions UUID[] DEFAULT ARRAY[]::UUID[], -- References to revenue_orchestration_decisions

  -- Execution
  status VARCHAR DEFAULT 'available', -- available, in_progress, completed, failed
  started_at TIMESTAMP,
  completed_at TIMESTAMP,

  created_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_revenue_stack_tenant ON abos.revenue_stacking_opportunities(tenant_id, opportunity_rank);

-- Cash flow forecasting engine
CREATE TABLE abos.cash_flow_forecasts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  forecast_date DATE NOT NULL,
  days_ahead INT, -- 1, 7, 14, 30, 60, 90

  -- Forecast components
  cash_on_hand NUMERIC NOT NULL,
  predicted_inflows NUMERIC, -- sales, receivables
  predicted_outflows NUMERIC, -- payroll, vendor, taxes
  net_cash_change NUMERIC,

  -- Risk factors
  risk_alerts TEXT[], -- e.g., ['tax_bracket_approaching', 'payroll_spike', 'vendor_payment']

  -- Model metadata
  model_version VARCHAR,
  confidence NUMERIC, -- 0-1

  created_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_cash_forecast_tenant ON abos.cash_flow_forecasts(tenant_id, forecast_date DESC);

-- Autonomous execution audit trail (for compliance + transparency)
CREATE TABLE abos.execution_audit_trail (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,

  decision_id UUID NOT NULL REFERENCES abos.revenue_orchestration_decisions(id),
  action_type VARCHAR NOT NULL, -- 'pricing_update', 'order_placed', 'email_sent', 'rpc_called'

  -- What was executed
  module_name VARCHAR NOT NULL, -- 'inventory_system', 'pricing_engine', etc.
  action_details JSONB NOT NULL,

  -- Execution result
  success BOOLEAN,
  error_message TEXT,

  -- Traceback
  initiated_by VARCHAR DEFAULT 'autonomous', -- 'autonomous' or user UUID
  timestamp TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_audit_tenant ON abos.execution_audit_trail(tenant_id);
CREATE INDEX idx_audit_decision ON abos.execution_audit_trail(decision_id);

-- Grants for execution
GRANT ALL ON abos.revenue_orchestration_decisions TO authenticated;
GRANT ALL ON abos.autonomous_recommendations TO authenticated;
GRANT ALL ON abos.revenue_stacking_opportunities TO authenticated;
GRANT ALL ON abos.cash_flow_forecasts TO authenticated;
GRANT ALL ON abos.execution_audit_trail TO authenticated;

-- Enable RLS
ALTER TABLE abos.revenue_orchestration_decisions ENABLE ROW LEVEL SECURITY;
ALTER TABLE abos.autonomous_recommendations ENABLE ROW LEVEL SECURITY;
ALTER TABLE abos.revenue_stacking_opportunities ENABLE ROW LEVEL SECURITY;
ALTER TABLE abos.cash_flow_forecasts ENABLE ROW LEVEL SECURITY;
ALTER TABLE abos.execution_audit_trail ENABLE ROW LEVEL SECURITY;

-- RLS Policies: Tenants see only their data
CREATE POLICY "Users can view own tenant revenue decisions" ON abos.revenue_orchestration_decisions
  FOR SELECT USING (
    tenant_id = (SELECT current_tenant_id())
  );

CREATE POLICY "Users can insert revenue decisions" ON abos.revenue_orchestration_decisions
  FOR INSERT WITH CHECK (
    tenant_id = (SELECT current_tenant_id())
  );

CREATE POLICY "Users can update own decisions" ON abos.revenue_orchestration_decisions
  FOR UPDATE USING (
    tenant_id = (SELECT current_tenant_id())
  );

-- Apply same RLS to all ABOS tables
CREATE POLICY "Users can view own tenant recommendations" ON abos.autonomous_recommendations
  FOR SELECT USING (tenant_id = (SELECT current_tenant_id()));
CREATE POLICY "Users can insert recommendations" ON abos.autonomous_recommendations
  FOR INSERT WITH CHECK (tenant_id = (SELECT current_tenant_id()));

CREATE POLICY "Users can view own revenue stacking" ON abos.revenue_stacking_opportunities
  FOR SELECT USING (tenant_id = (SELECT current_tenant_id()));

CREATE POLICY "Users can view cash forecasts" ON abos.cash_flow_forecasts
  FOR SELECT USING (tenant_id = (SELECT current_tenant_id()));

CREATE POLICY "Users can view audit trail" ON abos.execution_audit_trail
  FOR SELECT USING (tenant_id = (SELECT current_tenant_id()));

-- Function: Check if autonomous execution is enabled for tenant
CREATE OR REPLACE FUNCTION abos.is_autonomous_execution_enabled(p_tenant_id UUID)
RETURNS BOOLEAN
LANGUAGE SQL
STABLE
AS $$
  SELECT COALESCE(
    (SELECT value::boolean FROM auth.tenant_settings
     WHERE tenant_id = p_tenant_id AND key = 'abos_autonomous_execution_enabled'),
    true -- Default: enabled
  );
$$;

-- Audit function: Log all executions
CREATE OR REPLACE FUNCTION abos.audit_execution(
  p_tenant_id UUID,
  p_decision_id UUID,
  p_action_type VARCHAR,
  p_module_name VARCHAR,
  p_action_details JSONB,
  p_success BOOLEAN,
  p_error_message TEXT DEFAULT NULL
)
RETURNS UUID
LANGUAGE SQL
AS $$
  INSERT INTO abos.execution_audit_trail (
    tenant_id, decision_id, action_type, module_name,
    action_details, success, error_message, initiated_by
  ) VALUES (
    p_tenant_id, p_decision_id, p_action_type, p_module_name,
    p_action_details, p_success, p_error_message, 'autonomous'
  )
  RETURNING id;
$$;
