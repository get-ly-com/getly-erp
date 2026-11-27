-- Migration 3203: Profit Reinvestment & Fund Performance

CREATE TABLE venture_capital.profit_reinvestment_config (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  fund_id UUID NOT NULL UNIQUE REFERENCES venture_capital.venture_funds(id) ON DELETE CASCADE,
  profit_threshold_percentage NUMERIC(5, 2) DEFAULT 20.0,
  reinvest_percentage NUMERIC(5, 2) DEFAULT 80.0,
  new_spawn_rate INTEGER DEFAULT 10,
  reinvestment_schedule TEXT DEFAULT 'quarterly',
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

CREATE TABLE venture_capital.fund_performance_tracking (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  fund_id UUID NOT NULL REFERENCES venture_capital.venture_funds(id) ON DELETE CASCADE,
  period TEXT NOT NULL,
  deployed_in_period NUMERIC(18, 2) DEFAULT 0,
  returns_in_period NUMERIC(18, 2) DEFAULT 0,
  roi_percentage NUMERIC(5, 4) DEFAULT 0,
  num_companies_spawned INTEGER DEFAULT 0,
  created_at TIMESTAMP DEFAULT now(),
  UNIQUE (fund_id, period)
);

CREATE INDEX idx_performance_fund ON venture_capital.fund_performance_tracking(fund_id);
CREATE INDEX idx_performance_period ON venture_capital.fund_performance_tracking(period);
CREATE INDEX idx_performance_roi ON venture_capital.fund_performance_tracking(roi_percentage DESC);

CREATE TABLE venture_capital.exit_events (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  fund_id UUID NOT NULL REFERENCES venture_capital.venture_funds(id) ON DELETE CASCADE,
  exit_type TEXT NOT NULL CHECK (exit_type IN ('acquisition', 'ipo', 'dividend', 'dissolution')),
  exit_valuation NUMERIC(18, 2),
  exit_date DATE NOT NULL,
  profit_realized NUMERIC(18, 2),
  created_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_exit_company ON venture_capital.exit_events(company_id);
CREATE INDEX idx_exit_fund ON venture_capital.exit_events(fund_id);
CREATE INDEX idx_exit_type ON venture_capital.exit_events(exit_type);

ALTER TABLE venture_capital.profit_reinvestment_config ENABLE ROW LEVEL SECURITY;
ALTER TABLE venture_capital.fund_performance_tracking ENABLE ROW LEVEL SECURITY;
ALTER TABLE venture_capital.exit_events ENABLE ROW LEVEL SECURITY;

CREATE POLICY "reinvestment_config_via_fund" ON venture_capital.profit_reinvestment_config
  FOR ALL USING (
    fund_id IN (
      SELECT id FROM venture_capital.venture_funds
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'
    )
  );

CREATE POLICY "performance_tracking_via_fund" ON venture_capital.fund_performance_tracking
  FOR ALL USING (
    fund_id IN (
      SELECT id FROM venture_capital.venture_funds
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'
    )
  );

CREATE POLICY "exit_events_via_fund" ON venture_capital.exit_events
  FOR ALL USING (
    fund_id IN (
      SELECT id FROM venture_capital.venture_funds
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'
    )
  );
