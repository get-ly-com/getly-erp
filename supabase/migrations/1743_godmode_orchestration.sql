-- Phase 9: Supply Chain God-Mode Assistant - Orchestration Tables
-- Conversational AI interface for supply chain orchestration and automation

-- Core godmode requirements table
CREATE TABLE IF NOT EXISTS supply_chain.godmode_requirements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  network_id uuid NOT NULL REFERENCES supply_chain.networks(id) ON DELETE CASCADE,
  requirement_text text NOT NULL,
  parsed_requirements jsonb NOT NULL DEFAULT '{}',
  quantity integer,
  location text,
  lead_time_days integer,
  budget_per_unit numeric,
  esg_score_minimum integer CHECK (esg_score_minimum >= 0 AND esg_score_minimum <= 100),
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'processing', 'optimized', 'executed', 'failed')),
  confidence_score numeric DEFAULT 0 CHECK (confidence_score >= 0 AND confidence_score <= 1),
  created_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  metadata jsonb DEFAULT '{}'::jsonb
);

CREATE INDEX idx_godmode_requirements_tenant ON supply_chain.godmode_requirements(tenant_id);
CREATE INDEX idx_godmode_requirements_network ON supply_chain.godmode_requirements(network_id);
CREATE INDEX idx_godmode_requirements_status ON supply_chain.godmode_requirements(status);

-- Godmode optimization results table
CREATE TABLE IF NOT EXISTS supply_chain.godmode_optimizations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  requirement_id uuid NOT NULL REFERENCES supply_chain.godmode_requirements(id) ON DELETE CASCADE,
  optimization_type text NOT NULL CHECK (optimization_type IN ('cost', 'time', 'quality', 'esg', 'risk', 'balanced')),
  primary_solution jsonb NOT NULL,
  alternatives jsonb[] NOT NULL DEFAULT ARRAY[]::jsonb[],
  total_cost numeric,
  estimated_lead_time integer,
  quality_score numeric CHECK (quality_score >= 0 AND quality_score <= 100),
  esg_score numeric CHECK (esg_score >= 0 AND esg_score <= 100),
  risk_score numeric CHECK (risk_score >= 0 AND risk_score <= 100),
  sourcing_routes jsonb NOT NULL DEFAULT '[]',
  created_at timestamptz NOT NULL DEFAULT now(),
  metadata jsonb DEFAULT '{}'::jsonb
);

CREATE INDEX idx_godmode_optimizations_tenant ON supply_chain.godmode_optimizations(tenant_id);
CREATE INDEX idx_godmode_optimizations_requirement ON supply_chain.godmode_optimizations(requirement_id);
CREATE INDEX idx_godmode_optimizations_type ON supply_chain.godmode_optimizations(optimization_type);

-- Godmode decisions table (audit trail)
CREATE TABLE IF NOT EXISTS supply_chain.godmode_decisions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  requirement_id uuid NOT NULL REFERENCES supply_chain.godmode_requirements(id) ON DELETE CASCADE,
  optimization_id uuid REFERENCES supply_chain.godmode_optimizations(id) ON DELETE CASCADE,
  decision_type text NOT NULL CHECK (decision_type IN ('parse', 'optimize', 'select', 'execute', 'override', 'rollback')),
  decision_data jsonb NOT NULL,
  reasoning text,
  made_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  approval_status text NOT NULL DEFAULT 'pending' CHECK (approval_status IN ('pending', 'approved', 'rejected')),
  created_at timestamptz NOT NULL DEFAULT now(),
  metadata jsonb DEFAULT '{}'::jsonb
);

CREATE INDEX idx_godmode_decisions_tenant ON supply_chain.godmode_decisions(tenant_id);
CREATE INDEX idx_godmode_decisions_requirement ON supply_chain.godmode_decisions(requirement_id);
CREATE INDEX idx_godmode_decisions_type ON supply_chain.godmode_decisions(decision_type);

-- Godmode global rules table
CREATE TABLE IF NOT EXISTS supply_chain.godmode_global_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  rule_name text NOT NULL,
  rule_type text NOT NULL CHECK (rule_type IN ('cost_ceiling', 'time_ceiling', 'esg_minimum', 'quality_minimum', 'supplier_whitelist', 'region_constraint', 'risk_threshold')),
  rule_value jsonb NOT NULL,
  priority integer DEFAULT 100 CHECK (priority > 0 AND priority <= 1000),
  is_active boolean NOT NULL DEFAULT true,
  created_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  metadata jsonb DEFAULT '{}'::jsonb,
  UNIQUE(tenant_id, rule_name)
);

CREATE INDEX idx_godmode_rules_tenant ON supply_chain.godmode_global_rules(tenant_id);
CREATE INDEX idx_godmode_rules_active ON supply_chain.godmode_global_rules(is_active);

-- Godmode execution plans table
CREATE TABLE IF NOT EXISTS supply_chain.godmode_execution_plans (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  optimization_id uuid NOT NULL REFERENCES supply_chain.godmode_optimizations(id) ON DELETE CASCADE,
  plan_steps jsonb[] NOT NULL DEFAULT ARRAY[]::jsonb[],
  total_cost numeric,
  estimated_duration_days integer,
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'ready', 'executing', 'completed', 'paused', 'failed')),
  progress_percent integer DEFAULT 0 CHECK (progress_percent >= 0 AND progress_percent <= 100),
  started_at timestamptz,
  completed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  metadata jsonb DEFAULT '{}'::jsonb
);

CREATE INDEX idx_godmode_plans_tenant ON supply_chain.godmode_execution_plans(tenant_id);
CREATE INDEX idx_godmode_plans_optimization ON supply_chain.godmode_execution_plans(optimization_id);
CREATE INDEX idx_godmode_plans_status ON supply_chain.godmode_execution_plans(status);

-- Trigger to update updated_at timestamps
CREATE OR REPLACE FUNCTION supply_chain.update_godmode_timestamp()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER godmode_requirements_update_timestamp
BEFORE UPDATE ON supply_chain.godmode_requirements
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_godmode_timestamp();

CREATE TRIGGER godmode_rules_update_timestamp
BEFORE UPDATE ON supply_chain.godmode_global_rules
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_godmode_timestamp();

CREATE TRIGGER godmode_plans_update_timestamp
BEFORE UPDATE ON supply_chain.godmode_execution_plans
FOR EACH ROW
EXECUTE FUNCTION supply_chain.update_godmode_timestamp();

-- Enable RLS
ALTER TABLE supply_chain.godmode_requirements ENABLE ROW LEVEL SECURITY;
ALTER TABLE supply_chain.godmode_optimizations ENABLE ROW LEVEL SECURITY;
ALTER TABLE supply_chain.godmode_decisions ENABLE ROW LEVEL SECURITY;
ALTER TABLE supply_chain.godmode_global_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE supply_chain.godmode_execution_plans ENABLE ROW LEVEL SECURITY;

-- RLS policies (tenant-based access)
CREATE POLICY godmode_requirements_access ON supply_chain.godmode_requirements
  FOR ALL USING (tenant_id = auth.uid_to_tenant());

CREATE POLICY godmode_optimizations_access ON supply_chain.godmode_optimizations
  FOR ALL USING (tenant_id = auth.uid_to_tenant());

CREATE POLICY godmode_decisions_access ON supply_chain.godmode_decisions
  FOR ALL USING (tenant_id = auth.uid_to_tenant());

CREATE POLICY godmode_rules_access ON supply_chain.godmode_global_rules
  FOR ALL USING (tenant_id = auth.uid_to_tenant());

CREATE POLICY godmode_plans_access ON supply_chain.godmode_execution_plans
  FOR ALL USING (tenant_id = auth.uid_to_tenant());
