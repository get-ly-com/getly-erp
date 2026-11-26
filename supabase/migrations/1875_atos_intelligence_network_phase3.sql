-- ATOS Phase 3: Intelligence Network
-- Migration 1875: Cross-company benchmarks, anomaly detection, market signals

-- Network Signals: What's happening across your industry
CREATE TABLE IF NOT EXISTS core.atos_network_signals (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  trade_id int NOT NULL REFERENCES core.trades(id) ON DELETE CASCADE,
  country_code text NOT NULL,

  -- Signal Classification
  signal_type text NOT NULL,
  signal_title text NOT NULL,
  signal_description text,

  CONSTRAINT valid_signal_type CHECK (signal_type IN (
    'pricing_opportunity', 'anomaly_alert', 'competitor_alert', 'market_shift',
    'regulatory_change', 'skill_shortage', 'demand_spike', 'efficiency_improvement'
  )),

  -- Data Foundation
  aggregated_data_points int, -- How many businesses this is based on
  confidence_score numeric(3,2) NOT NULL DEFAULT 0.80,

  -- Impact Assessment
  revenue_opportunity numeric(15,2),
  cost_saving_opportunity numeric(15,2),
  time_sensitivity text DEFAULT 'medium', -- 'urgent', 'high', 'medium', 'low'

  -- Recommended Action
  recommended_action text,
  estimated_implementation_days int,

  created_at timestamp WITH TIME ZONE DEFAULT now(),
  updated_at timestamp WITH TIME ZONE DEFAULT now(),

  UNIQUE(trade_id, country_code, signal_title)
);

CREATE INDEX IF NOT EXISTS idx_network_signals_trade_country
  ON core.atos_network_signals(trade_id, country_code);

CREATE INDEX IF NOT EXISTS idx_network_signals_opportunity
  ON core.atos_network_signals(revenue_opportunity DESC NULLS LAST)
  WHERE revenue_opportunity > 0;

ALTER TABLE core.atos_network_signals ENABLE ROW LEVEL SECURITY;

COMMENT ON TABLE core.atos_network_signals IS 'ATOS Phase 3: Intelligence Network. Market signals derived from anonymized data across your industry.';


-- Anomaly Detection: When something''s unusual
CREATE TABLE IF NOT EXISTS core.atos_anomaly_detection (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES core.companies(id) ON DELETE CASCADE,
  trade_id int NOT NULL REFERENCES core.trades(id) ON DELETE CASCADE,

  -- What Changed
  metric_name text NOT NULL,
  metric_description text,

  -- The Anomaly
  expected_value numeric,
  actual_value numeric,
  deviation_percent numeric(5,2),

  -- Classification
  anomaly_type text NOT NULL,

  CONSTRAINT valid_anomaly_type CHECK (anomaly_type IN (
    'positive_opportunity', 'negative_risk', 'neutral_variance'
  )),

  -- Root Cause Analysis
  root_cause_hypothesis text,
  confidence_in_cause numeric(3,2),

  -- Recommended Response
  recommended_action text,
  estimated_impact numeric(15,2),

  -- Tracking
  status text DEFAULT 'new',
  acknowledged_at timestamp WITH TIME ZONE,
  action_taken_at timestamp WITH TIME ZONE,

  CONSTRAINT valid_anomaly_status CHECK (status IN ('new', 'acknowledged', 'investigating', 'actioned', 'dismissed')),

  created_at timestamp WITH TIME ZONE DEFAULT now(),
  updated_at timestamp WITH TIME ZONE DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_anomaly_tenant_created
  ON core.atos_anomaly_detection(tenant_id, created_at DESC)
  WHERE status IN ('new', 'acknowledged');

CREATE INDEX IF NOT EXISTS idx_anomaly_type
  ON core.atos_anomaly_detection(anomaly_type);

ALTER TABLE core.atos_anomaly_detection ENABLE ROW LEVEL SECURITY;

CREATE POLICY anomaly_tenant_isolation
  ON core.atos_anomaly_detection
  FOR ALL
  USING (tenant_id = auth.jwt_claim('tenant_id')::uuid);

COMMENT ON TABLE core.atos_anomaly_detection IS 'ATOS Phase 3: Anomaly detection. When your metrics deviate from expected patterns, an anomaly is flagged with root cause analysis.';


-- RPC: Get Intelligence Summary
CREATE OR REPLACE FUNCTION core.atos_get_intelligence_summary(
  p_tenant_id uuid,
  p_trade_id int
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_signals jsonb;
  v_anomalies jsonb;
  v_opportunities jsonb;
  v_response jsonb;
BEGIN
  -- Get active market signals for this trade
  SELECT jsonb_agg(jsonb_build_object(
    'id', id,
    'title', signal_title,
    'type', signal_type,
    'opportunity', revenue_opportunity,
    'time_sensitivity', time_sensitivity,
    'recommended_action', recommended_action
  ))
  INTO v_signals
  FROM core.atos_network_signals
  WHERE trade_id = p_trade_id
    AND country_code = (SELECT country FROM core.companies WHERE id = p_tenant_id)
    AND created_at > NOW() - INTERVAL '7 days'
  ORDER BY revenue_opportunity DESC NULLS LAST
  LIMIT 10;

  -- Get active anomalies for this company
  SELECT jsonb_agg(jsonb_build_object(
    'id', id,
    'metric', metric_name,
    'expected', expected_value,
    'actual', actual_value,
    'deviation_percent', deviation_percent,
    'type', anomaly_type,
    'recommended_action', recommended_action
  ))
  INTO v_anomalies
  FROM core.atos_anomaly_detection
  WHERE tenant_id = p_tenant_id AND status IN ('new', 'acknowledged')
  ORDER BY created_at DESC
  LIMIT 10;

  -- Calculate total opportunities
  SELECT jsonb_build_object(
    'total_revenue_opportunity', COALESCE(SUM(revenue_opportunity), 0),
    'total_cost_saving_opportunity', COALESCE(SUM(cost_saving_opportunity), 0)
  )
  INTO v_opportunities
  FROM core.atos_network_signals
  WHERE trade_id = p_trade_id
    AND country_code = (SELECT country FROM core.companies WHERE id = p_tenant_id);

  v_response := jsonb_build_object(
    'market_signals', COALESCE(v_signals, '[]'::jsonb),
    'anomalies', COALESCE(v_anomalies, '[]'::jsonb),
    'opportunities', COALESCE(v_opportunities, jsonb_build_object('total_revenue_opportunity', 0, 'total_cost_saving_opportunity', 0)),
    'generated_at', NOW()
  );

  RETURN v_response;
END;
$$;

COMMENT ON FUNCTION core.atos_get_intelligence_summary(uuid, int) IS 'Get market intelligence summary: signals, anomalies, and opportunities for your trade.';


-- Seed intelligence data for plumbing in London
INSERT INTO core.atos_network_signals (
  trade_id, country_code, signal_type, signal_title, signal_description,
  aggregated_data_points, confidence_score, revenue_opportunity, time_sensitivity,
  recommended_action
)
SELECT
  t.id,
  'GB',
  'pricing_opportunity',
  'Plumbing rate increase opportunity in London',
  'Peer analysis shows plumbers in London can increase hourly rates by 15% (£85→£98/hr) while maintaining demand.',
  127,
  0.92,
  18000, -- Assuming 2 crew working 1000 hours/year at £9 increase
  'high',
  'Test 15% price increase on new enquiries, monitor lead conversion rate'
FROM core.trades t
WHERE t.trade_code = 'plumbing'
LIMIT 1;
