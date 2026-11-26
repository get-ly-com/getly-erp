-- Migration 1850: Setup Sessions (Master tracking)
-- SETUP GODMODE: Phase 1 - Setup Initiated
CREATE TABLE setup_sessions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  company_id UUID NOT NULL REFERENCES companies(id) ON DELETE CASCADE,

  -- Setup Journey
  phase INT NOT NULL DEFAULT 1, -- 1=initiate, 2=learning, 3=outcomes, 4=migration, 5=viral, 6=copilot
  status TEXT NOT NULL DEFAULT 'in_progress', -- in_progress, live, complete, failed
  progress_pct INT NOT NULL DEFAULT 0, -- 0-100

  -- Auto-Detection
  detected_industry_id INT REFERENCES industry_configs(id),
  detected_country_code VARCHAR(2),
  company_size TEXT, -- small, medium, enterprise
  revenue_model TEXT, -- b2b, b2c, hybrid

  -- Learning Phase
  learning_started_at TIMESTAMPTZ,
  learning_confidence DECIMAL(5,2) DEFAULT 0, -- 0-100
  behavior_patterns_count INT DEFAULT 0,
  workflows_auto_tuned INT DEFAULT 0,

  -- Outcomes
  compliance_score DECIMAL(5,2) DEFAULT 0, -- 0-100
  working_capital_freed_usd DECIMAL(15,2) DEFAULT 0,
  process_hours_saved DECIMAL(10,2) DEFAULT 0,
  revenue_impact_pct DECIMAL(5,2) DEFAULT 0,
  billing_multiplier DECIMAL(3,2) DEFAULT 1.0, -- 0.6-1.5x

  -- Timeline
  initiated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  learning_phase_at TIMESTAMPTZ,
  went_live_at TIMESTAMPTZ,
  completed_at TIMESTAMPTZ,

  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_setup_sessions_tenant ON setup_sessions(tenant_id);
CREATE INDEX idx_setup_sessions_company ON setup_sessions(company_id);
CREATE INDEX idx_setup_sessions_status ON setup_sessions(status);
CREATE INDEX idx_setup_sessions_phase ON setup_sessions(phase);
