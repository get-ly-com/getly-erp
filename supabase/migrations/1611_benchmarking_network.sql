-- Migration 1611: Industry Benchmarking Network
-- Purpose: Collect and aggregate anonymous metrics from all SaaS instances
-- Author: Claude Godmode Builder
-- Date: 2026-11-26

-- Daily Metrics Collection
CREATE TABLE IF NOT EXISTS benchmarks_daily (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  saas_instance_id UUID NOT NULL REFERENCES developer_saas_instances(id) ON DELETE CASCADE,

  -- Classification
  industry_code TEXT NOT NULL,
  country_code TEXT NOT NULL,
  collection_date DATE NOT NULL,

  -- Business Metrics
  total_revenue DECIMAL(15, 2),
  active_users INT,
  total_transactions INT,
  avg_transaction_value DECIMAL(10, 2),
  conversion_rate DECIMAL(5, 4),
  retention_rate DECIMAL(5, 4),
  churn_rate DECIMAL(5, 4),

  -- Engagement
  daily_active_users INT,
  weekly_active_users INT,
  user_sessions INT,
  avg_session_duration INT, -- seconds

  -- Quality & Compliance
  compliance_violations INT DEFAULT 0,
  error_rate DECIMAL(5, 4),
  uptime_percentage DECIMAL(5, 2),
  avg_response_time_ms INT,

  -- Pain Points (anonymized)
  top_pain_points TEXT[],
  feature_requests TEXT[],
  support_tickets INT,
  avg_resolution_time_hours INT,

  -- Performance
  peak_concurrent_users INT,
  peak_hour TEXT, -- HH:MM format

  metadata JSONB DEFAULT '{}',

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),

  CONSTRAINT metrics_unique UNIQUE (saas_instance_id, collection_date),
  CONSTRAINT valid_rates CHECK (
    (conversion_rate >= 0 AND conversion_rate <= 1) OR conversion_rate IS NULL
  )
);

CREATE INDEX idx_benchmarks_daily_industry_country_date
  ON benchmarks_daily(industry_code, country_code, collection_date DESC);
CREATE INDEX idx_benchmarks_daily_saas
  ON benchmarks_daily(saas_instance_id);
CREATE INDEX idx_benchmarks_daily_date
  ON benchmarks_daily(collection_date DESC);

-- Aggregated Industry Benchmarks
CREATE TABLE IF NOT EXISTS industry_benchmarks_aggregated (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),

  -- Classification
  industry_code TEXT NOT NULL,
  country_code TEXT NOT NULL,
  aggregation_date DATE NOT NULL,

  -- Descriptive Stats
  saas_count INT NOT NULL DEFAULT 0,

  -- Revenue Stats
  revenue_p10 DECIMAL(15, 2),
  revenue_p25 DECIMAL(15, 2),
  revenue_p50 DECIMAL(15, 2), -- median
  revenue_p75 DECIMAL(15, 2),
  revenue_p90 DECIMAL(15, 2),
  revenue_mean DECIMAL(15, 2),
  revenue_stddev DECIMAL(15, 2),

  -- User Metrics
  avg_active_users INT,
  avg_conversion_rate DECIMAL(5, 4),
  avg_retention_rate DECIMAL(5, 4),
  avg_churn_rate DECIMAL(5, 4),

  -- Engagement
  avg_daily_active_users INT,
  avg_session_duration INT,

  -- Quality
  avg_compliance_violations INT,
  avg_error_rate DECIMAL(5, 4),
  avg_uptime_percentage DECIMAL(5, 2),
  avg_response_time_ms INT,

  -- Trend Analysis
  revenue_trend_30d DECIMAL(5, 2), -- percentage change
  user_growth_30d DECIMAL(5, 2),
  retention_trend_30d DECIMAL(5, 2),

  -- Top Issues
  top_pain_points TEXT[],
  emerging_issues TEXT[],

  -- Metadata
  last_updated TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  metadata JSONB DEFAULT '{}',

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),

  UNIQUE (industry_code, country_code, aggregation_date)
);

CREATE INDEX idx_industry_benchmarks_aggregated_lookup
  ON industry_benchmarks_aggregated(industry_code, country_code);
CREATE INDEX idx_industry_benchmarks_aggregated_date
  ON industry_benchmarks_aggregated(aggregation_date DESC);

-- Peer-Proven Playbooks
CREATE TABLE IF NOT EXISTS peer_playbooks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),

  -- Classification
  industry_code TEXT NOT NULL,
  country_code TEXT,

  -- Content
  title TEXT NOT NULL,
  description TEXT,
  implementation_steps JSONB NOT NULL, -- Array of {step, description, tools}
  expected_impact JSONB, -- {revenue_impact: "23%", effort: "2 days"}
  estimated_implementation_days INT,
  success_stories TEXT[],

  -- Engagement
  implementation_count INT DEFAULT 0,
  avg_implementation_success_rate DECIMAL(3, 2),
  votes_up INT DEFAULT 0,
  votes_down INT DEFAULT 0,
  comments_count INT DEFAULT 0,

  -- Metadata
  source_saas_id UUID REFERENCES developer_saas_instances(id),
  created_by_email TEXT,
  verified BOOLEAN DEFAULT FALSE,
  verification_date TIMESTAMP WITH TIME ZONE,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),

  CONSTRAINT positive_votes CHECK (votes_up >= 0 AND votes_down >= 0)
);

CREATE INDEX idx_peer_playbooks_industry_country
  ON peer_playbooks(industry_code, country_code);
CREATE INDEX idx_peer_playbooks_popularity
  ON peer_playbooks(votes_up DESC, votes_down ASC);
CREATE INDEX idx_peer_playbooks_verified
  ON peer_playbooks(verified, votes_up DESC) WHERE verified = TRUE;

-- SaaS Performance Comparison (for dashboard)
CREATE TABLE IF NOT EXISTS saas_performance_snapshot (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  saas_instance_id UUID NOT NULL REFERENCES developer_saas_instances(id) ON DELETE CASCADE,

  snapshot_date DATE NOT NULL,

  -- vs Peers Comparison
  revenue_vs_peer_percentile INT, -- 0-100
  users_vs_peer_percentile INT,
  conversion_vs_peer_percentile INT,
  retention_vs_peer_percentile INT,
  compliance_vs_peer_percentile INT,
  uptime_vs_peer_percentile INT,

  -- Peer Group
  peer_count INT,
  peer_average_revenue DECIMAL(15, 2),

  -- Recommendations
  improvement_areas TEXT[],
  winning_areas TEXT[],
  next_actions JSONB,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),

  UNIQUE (saas_instance_id, snapshot_date)
);

CREATE INDEX idx_saas_performance_snapshot_saas
  ON saas_performance_snapshot(saas_instance_id);
CREATE INDEX idx_saas_performance_snapshot_date
  ON saas_performance_snapshot(snapshot_date DESC);

-- Enable RLS
ALTER TABLE benchmarks_daily ENABLE ROW LEVEL SECURITY;
ALTER TABLE industry_benchmarks_aggregated ENABLE ROW LEVEL SECURITY;
ALTER TABLE peer_playbooks ENABLE ROW LEVEL SECURITY;
ALTER TABLE saas_performance_snapshot ENABLE ROW LEVEL SECURITY;

-- RLS Policies - Benchmarks are mostly public (anonymized)
CREATE POLICY "Public can read aggregated benchmarks"
  ON industry_benchmarks_aggregated
  FOR SELECT
  USING (TRUE);

CREATE POLICY "Public can read verified playbooks"
  ON peer_playbooks
  FOR SELECT
  USING (verified = TRUE);

CREATE POLICY "SaaS owners can read their own daily metrics"
  ON benchmarks_daily
  FOR SELECT
  USING (
    EXISTS (
      SELECT 1 FROM developer_saas_instances dsi
      WHERE dsi.id = saas_instance_id
      AND dsi.owner_email = auth.email()
    )
  );

CREATE POLICY "SaaS owners can read their performance snapshot"
  ON saas_performance_snapshot
  FOR SELECT
  USING (
    EXISTS (
      SELECT 1 FROM developer_saas_instances dsi
      WHERE dsi.id = saas_instance_id
      AND dsi.owner_email = auth.email()
    )
  );

-- Grants
GRANT SELECT ON industry_benchmarks_aggregated TO authenticated;
GRANT SELECT ON peer_playbooks TO authenticated;
GRANT SELECT ON benchmarks_daily TO authenticated;
GRANT SELECT ON saas_performance_snapshot TO authenticated;

GRANT ALL ON benchmarks_daily TO service_role;
GRANT ALL ON industry_benchmarks_aggregated TO service_role;
GRANT ALL ON peer_playbooks TO service_role;
GRANT ALL ON saas_performance_snapshot TO service_role;

-- Helper Functions

-- Function to submit daily metrics
CREATE OR REPLACE FUNCTION submit_daily_metrics(
  p_saas_id UUID,
  p_metrics JSONB
)
RETURNS JSONB AS $$
DECLARE
  v_industry_code TEXT;
  v_country_code TEXT;
BEGIN
  -- Verify SaaS instance and get details
  SELECT industry_code, countries[1] INTO v_industry_code, v_country_code
  FROM developer_saas_instances
  WHERE id = p_saas_id;

  IF v_industry_code IS NULL THEN
    RAISE EXCEPTION 'Invalid SaaS instance';
  END IF;

  -- Insert metrics
  INSERT INTO benchmarks_daily (
    saas_instance_id,
    industry_code,
    country_code,
    collection_date,
    total_revenue,
    active_users,
    total_transactions,
    avg_transaction_value,
    conversion_rate,
    retention_rate,
    churn_rate,
    daily_active_users,
    top_pain_points,
    metadata
  ) VALUES (
    p_saas_id,
    v_industry_code,
    v_country_code,
    CURRENT_DATE,
    (p_metrics->>'total_revenue')::DECIMAL,
    (p_metrics->>'active_users')::INT,
    (p_metrics->>'total_transactions')::INT,
    (p_metrics->>'avg_transaction_value')::DECIMAL,
    (p_metrics->>'conversion_rate')::DECIMAL,
    (p_metrics->>'retention_rate')::DECIMAL,
    (p_metrics->>'churn_rate')::DECIMAL,
    (p_metrics->>'daily_active_users')::INT,
    (p_metrics->'top_pain_points')::TEXT[],
    p_metrics
  )
  ON CONFLICT (saas_instance_id, collection_date) DO UPDATE SET
    metadata = EXCLUDED.metadata,
    updated_at = NOW();

  RETURN jsonb_build_object(
    'status', 'submitted',
    'date', CURRENT_DATE
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Grants
GRANT EXECUTE ON FUNCTION submit_daily_metrics TO authenticated;
GRANT EXECUTE ON FUNCTION submit_daily_metrics TO service_role;

COMMENT ON TABLE benchmarks_daily IS 'Daily metrics collected from each SaaS instance';
COMMENT ON TABLE industry_benchmarks_aggregated IS 'Aggregated, anonymized benchmarks by industry/country';
COMMENT ON TABLE peer_playbooks IS 'Strategies that worked for peer SaaS companies';
COMMENT ON TABLE saas_performance_snapshot IS 'SaaS performance vs peer group at point in time';
