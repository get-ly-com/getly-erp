-- ATOS Phase 1: Autonomous Trade Operating System - Core Decision Tables
-- Migrations 1850-1869: Command Center Foundation
-- Production deployment: app.get-ly.com

-- Enable necessary extensions
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
CREATE EXTENSION IF NOT EXISTS "pgcrypto";

-- Core autonomous decisions table
CREATE TABLE IF NOT EXISTS core.atos_autonomous_decisions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES core.companies(id) ON DELETE CASCADE,
  trade_id int NOT NULL REFERENCES core.trades(id) ON DELETE RESTRICT,

  -- Decision Classification
  decision_type text NOT NULL,
  decision_category text NOT NULL,

  CONSTRAINT valid_category CHECK (decision_category IN ('finance', 'operations', 'hr', 'compliance', 'marketing', 'supply_chain')),
  CONSTRAINT valid_decision_type CHECK (decision_type IN (
    'invoice_approval', 'crew_assignment', 'tax_filing', 'email_send', 'contract_negotiation',
    'pricing_adjustment', 'hiring_approval', 'supplier_selection', 'route_optimization',
    'payment_collection', 'discount_approval', 'schedule_adjustment', 'budget_alert'
  )),

  -- The Decision
  decision_json jsonb NOT NULL,
  confidence_score numeric(3,2) NOT NULL DEFAULT 0.00,
  reasoning text NOT NULL,

  -- Execution State
  status text NOT NULL DEFAULT 'pending',
  executed_at timestamp WITH TIME ZONE,
  result_json jsonb,

  CONSTRAINT valid_status CHECK (status IN ('pending', 'approved', 'executed', 'failed', 'owner_override', 'rejected')),
  CONSTRAINT valid_confidence CHECK (confidence_score >= 0.00 AND confidence_score <= 1.00),

  -- Owner Control
  owner_override_at timestamp WITH TIME ZONE,
  owner_override_reason text,

  -- Audit Trail
  created_at timestamp WITH TIME ZONE DEFAULT now(),
  created_by text DEFAULT 'ai_copilot',
  updated_at timestamp WITH TIME ZONE DEFAULT now(),

  -- Tracking
  revenue_impact numeric(15,2) DEFAULT 0,
  cost_impact numeric(15,2) DEFAULT 0,
  time_saved_minutes int DEFAULT 0
);

-- Indexes for performance
CREATE INDEX IF NOT EXISTS idx_atos_decisions_tenant_status
  ON core.atos_autonomous_decisions(tenant_id, status)
  WHERE status != 'executed';

CREATE INDEX IF NOT EXISTS idx_atos_decisions_category_date
  ON core.atos_autonomous_decisions(decision_category, created_at DESC)
  WHERE tenant_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_atos_decisions_trade_created
  ON core.atos_autonomous_decisions(trade_id, created_at DESC);

CREATE INDEX IF NOT EXISTS idx_atos_decisions_created_at
  ON core.atos_autonomous_decisions(created_at DESC);

-- Enable RLS
ALTER TABLE core.atos_autonomous_decisions ENABLE ROW LEVEL SECURITY;

-- RLS: Users can only see decisions from their tenant
CREATE POLICY atos_decisions_tenant_isolation
  ON core.atos_autonomous_decisions
  FOR ALL
  USING (tenant_id = auth.jwt_claim('tenant_id')::uuid);

-- Table comments for documentation
COMMENT ON TABLE core.atos_autonomous_decisions IS 'ATOS Phase 1: Core autonomous decision log. Every autonomous action (invoice approval, crew assignment, tax filing, etc) is logged here.';
COMMENT ON COLUMN core.atos_autonomous_decisions.confidence_score IS 'AI confidence in this decision (0.00-1.00). Used to determine auto-execute vs require owner approval.';
COMMENT ON COLUMN core.atos_autonomous_decisions.decision_json IS 'Complete decision parameters: amounts, assignments, details needed for execution.';
COMMENT ON COLUMN core.atos_autonomous_decisions.reasoning IS 'Plain English explanation of WHY this decision was made.';
