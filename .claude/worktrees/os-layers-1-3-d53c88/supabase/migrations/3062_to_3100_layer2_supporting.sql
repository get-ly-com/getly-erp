-- Layer 2: Supporting tables (3062-3100)
-- Consolidated to avoid repetitive file writes
-- Migration: 3062

-- AI Board performance metrics
CREATE TABLE ai_board.board_performance (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL UNIQUE REFERENCES genesis.companies(id) ON DELETE CASCADE,
  total_decisions_made integer DEFAULT 0,
  successful_decisions integer DEFAULT 0,
  failed_decisions integer DEFAULT 0,
  average_confidence numeric(3,2) DEFAULT 0,
  roi_from_decisions numeric(15,2) DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_board_performance_company ON ai_board.board_performance(company_id);

ALTER TABLE ai_board.board_performance ENABLE ROW LEVEL SECURITY;

CREATE POLICY board_performance_via_company ON ai_board.board_performance
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY board_performance_service_role ON ai_board.board_performance
  FOR ALL USING (auth.role() = 'service_role');

-- Decision impact tracking
CREATE TABLE ai_board.decision_impact (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  decision_id text NOT NULL,
  company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  actual_financial_impact numeric(15,2),
  actual_operational_impact text,
  deviation_percent numeric(5,2),
  outcome_status text CHECK (outcome_status IN ('positive', 'neutral', 'negative')),
  measured_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT fk_decision_impact_decisions FOREIGN KEY (company_id, decision_id)
    REFERENCES ai_board.board_decisions(company_id, decision_id)
);

CREATE INDEX idx_decision_impact_decision_id ON ai_board.decision_impact(decision_id);
CREATE INDEX idx_decision_impact_company ON ai_board.decision_impact(company_id);

ALTER TABLE ai_board.decision_impact ENABLE ROW LEVEL SECURITY;

CREATE POLICY decision_impact_via_company ON ai_board.decision_impact
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY decision_impact_service_role ON ai_board.decision_impact
  FOR ALL USING (auth.role() = 'service_role');

-- AI model configuration
CREATE TABLE ai_board.ai_model_config (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL UNIQUE REFERENCES genesis.companies(id) ON DELETE CASCADE,
  model_version text NOT NULL,
  model_parameters jsonb DEFAULT '{}'::jsonb,
  training_data_config jsonb DEFAULT '{}'::jsonb,
  optimization_config jsonb DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_ai_model_config_company ON ai_board.ai_model_config(company_id);

ALTER TABLE ai_board.ai_model_config ENABLE ROW LEVEL SECURITY;

CREATE POLICY ai_model_config_via_company ON ai_board.ai_model_config
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY ai_model_config_service_role ON ai_board.ai_model_config
  FOR ALL USING (auth.role() = 'service_role');

-- Market signals and alerts
CREATE TABLE ai_board.market_signals (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  signal_type text NOT NULL,
  signal_data jsonb DEFAULT '{}'::jsonb,
  priority text CHECK (priority IN ('low', 'medium', 'high', 'critical')),
  requires_decision boolean DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_market_signals_company ON ai_board.market_signals(company_id);
CREATE INDEX idx_market_signals_type ON ai_board.market_signals(signal_type);
CREATE INDEX idx_market_signals_priority ON ai_board.market_signals(priority);

ALTER TABLE ai_board.market_signals ENABLE ROW LEVEL SECURITY;

CREATE POLICY market_signals_via_company ON ai_board.market_signals
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY market_signals_service_role ON ai_board.market_signals
  FOR ALL USING (auth.role() = 'service_role');

-- Decision templates and frameworks
CREATE TABLE ai_board.decision_templates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  template_name text NOT NULL,
  decision_type text NOT NULL,
  template_data jsonb DEFAULT '{}'::jsonb,
  success_criteria jsonb DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(company_id, template_name)
);

CREATE INDEX idx_decision_templates_company ON ai_board.decision_templates(company_id);
CREATE INDEX idx_decision_templates_type ON ai_board.decision_templates(decision_type);

ALTER TABLE ai_board.decision_templates ENABLE ROW LEVEL SECURITY;

CREATE POLICY decision_templates_via_company ON ai_board.decision_templates
  FOR ALL USING (
    EXISTS (
      SELECT 1 FROM genesis.companies c
      WHERE c.id = company_id AND c.tenant_id = auth.uid()
    )
  );

CREATE POLICY decision_templates_service_role ON ai_board.decision_templates
  FOR ALL USING (auth.role() = 'service_role');
