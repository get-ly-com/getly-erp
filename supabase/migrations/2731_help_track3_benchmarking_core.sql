-- HELP GODMODE TRACK 3: Benchmarking Intelligence (Migrations 2731-2745)
-- Production-level anonymized metrics aggregation across 1,350 industries x 189 countries

CREATE SCHEMA IF NOT EXISTS help_benchmarks;

-- Metric definitions (what we track)
CREATE TABLE help_benchmarks.metric_definitions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  metric_code TEXT UNIQUE NOT NULL,
  metric_name TEXT NOT NULL,

  -- Classification
  module TEXT NOT NULL,
  category TEXT NOT NULL,
  unit TEXT,

  -- Calculation
  calculation_method TEXT,
  formula TEXT,
  aggregation_type TEXT CHECK (aggregation_type IN ('avg', 'median', 'p25', 'p75', 'p90', 'p95', 'min', 'max')),

  -- Configuration
  is_financial BOOLEAN DEFAULT FALSE,
  is_operational BOOLEAN DEFAULT FALSE,
  benchmark_frequency TEXT CHECK (benchmark_frequency IN ('daily', 'weekly', 'monthly', 'quarterly')),

  -- Thresholds
  excellent_threshold DECIMAL(15,2),
  good_threshold DECIMAL(15,2),
  warning_threshold DECIMAL(15,2),

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- Anonymized tenant metrics (granular, company-level)
CREATE TABLE help_benchmarks.anonymized_metrics (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  metric_id UUID NOT NULL REFERENCES help_benchmarks.metric_definitions(id),

  -- Anonymization
  tenant_hash UUID NOT NULL, -- hash of tenant_id (irreversible)
  company_hash UUID NOT NULL,

  -- Classification
  industry_code TEXT NOT NULL,
  country_code CHAR(2) NOT NULL,
  company_size TEXT CHECK (company_size IN ('1-10', '11-50', '51-200', '201-500', '501-2000', '2001-10000', '10001+')),

  -- Metric value
  metric_value DECIMAL(15,2) NOT NULL,
  value_date DATE NOT NULL,

  -- Context
  year_month DATE,

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_anonymized_metrics_metric ON help_benchmarks.anonymized_metrics(metric_id, value_date DESC);
CREATE INDEX idx_anonymized_metrics_industry ON help_benchmarks.anonymized_metrics(industry_code, country_code, value_date DESC);
CREATE INDEX idx_anonymized_metrics_company_size ON help_benchmarks.anonymized_metrics(company_size, metric_id);

-- Industry benchmarks (aggregated, anonymized)
CREATE TABLE help_benchmarks.industry_benchmarks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  metric_id UUID NOT NULL REFERENCES help_benchmarks.metric_definitions(id),

  -- Aggregation dimensions
  industry_code TEXT NOT NULL,
  country_code CHAR(2),
  company_size TEXT,

  -- Time period
  year_month DATE NOT NULL,

  -- Aggregated values
  sample_size INT DEFAULT 0,
  average_value DECIMAL(15,2),
  median_value DECIMAL(15,2),
  p25_value DECIMAL(15,2),
  p75_value DECIMAL(15,2),
  p90_value DECIMAL(15,2),
  p95_value DECIMAL(15,2),
  min_value DECIMAL(15,2),
  max_value DECIMAL(15,2),

  -- Trend
  previous_month_value DECIMAL(15,2),
  trend_direction TEXT CHECK (trend_direction IN ('up', 'down', 'stable')),
  trend_percentage DECIMAL(5,2),

  -- Quality
  data_quality_score DECIMAL(5,2),

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),

  UNIQUE(metric_id, industry_code, country_code, company_size, year_month)
);

CREATE INDEX idx_industry_benchmarks_industry ON help_benchmarks.industry_benchmarks(industry_code, year_month DESC);
CREATE INDEX idx_industry_benchmarks_metric ON help_benchmarks.industry_benchmarks(metric_id, year_month DESC);

-- Peer groups (companies to compare against)
CREATE TABLE help_benchmarks.peer_groups (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Peer group definition
  peer_group_name TEXT,

  -- Matching criteria
  industry_code TEXT NOT NULL,
  country_code CHAR(2),
  company_size_range TEXT CHECK (company_size_range IN ('same', 'adjacent', 'all')),

  -- Peer statistics
  total_peers INT DEFAULT 0,
  average_competitor_count INT DEFAULT 0,

  -- Configuration
  is_custom BOOLEAN DEFAULT FALSE,
  manual_peer_ids UUID[] DEFAULT '{}',

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),

  UNIQUE(tenant_id, company_id, industry_code)
);

-- Tenant's current metrics (non-anonymized, for their view)
CREATE TABLE help_benchmarks.tenant_current_metrics (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,
  metric_id UUID NOT NULL REFERENCES help_benchmarks.metric_definitions(id),

  -- Current value
  current_value DECIMAL(15,2),
  as_of_date DATE DEFAULT CURRENT_DATE,

  -- Peer comparison
  peer_average DECIMAL(15,2),
  percentile_rank INT CHECK (percentile_rank >= 0 AND percentile_rank <= 100),
  peer_count INT DEFAULT 0,

  -- Performance
  status TEXT CHECK (status IN ('excellent', 'good', 'warning', 'critical')),
  change_vs_last_month DECIMAL(5,2),
  change_vs_last_quarter DECIMAL(5,2),

  -- Recommendation
  recommended_target DECIMAL(15,2),
  improvement_potential DECIMAL(15,2),

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),

  UNIQUE(tenant_id, company_id, metric_id)
);

CREATE INDEX idx_tenant_metrics_tenant ON help_benchmarks.tenant_current_metrics(tenant_id, company_id);
CREATE INDEX idx_tenant_metrics_status ON help_benchmarks.tenant_current_metrics(status);

-- Metric comparison reports (audit trail)
CREATE TABLE help_benchmarks.comparison_reports (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.users(id),
  company_id UUID NOT NULL,

  -- Report period
  report_date DATE DEFAULT CURRENT_DATE,
  period_type TEXT CHECK (period_type IN ('monthly', 'quarterly', 'annual')),

  -- Peer group
  peer_group_id UUID REFERENCES help_benchmarks.peer_groups(id),

  -- Report content
  metrics_analyzed INT DEFAULT 0,
  metrics_ahead_of_peers INT DEFAULT 0,
  metrics_behind_peers INT DEFAULT 0,

  -- Summary
  overall_percentile INT CHECK (overall_percentile >= 0 AND overall_percentile <= 100),
  key_gaps JSONB DEFAULT '[]',
  top_opportunities JSONB DEFAULT '[]',

  -- Recommendations
  recommendation_count INT DEFAULT 0,
  estimated_improvement_value DECIMAL(15,2),

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX idx_comparison_reports_tenant ON help_benchmarks.comparison_reports(tenant_id, report_date DESC);

-- Top performers (for learning/adoption)
CREATE TABLE help_benchmarks.top_performer_playbooks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  metric_id UUID NOT NULL REFERENCES help_benchmarks.metric_definitions(id),

  -- Performance criteria
  industry_code TEXT NOT NULL,
  country_code CHAR(2),
  company_size TEXT,

  -- Top performer signature (anonymized)
  performer_percentile INT DEFAULT 90,

  -- What they do differently
  workflow_signatures JSONB DEFAULT '[]',
  config_patterns JSONB DEFAULT '[]',
  integration_patterns JSONB DEFAULT '[]',

  -- Adoption mechanics
  implementation_steps TEXT[] DEFAULT '{}',
  estimated_adoption_time_hours INT,
  success_rate_percentage DECIMAL(5,2),

  -- Impact
  expected_improvement DECIMAL(15,2),

  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- Grants
GRANT SELECT ON help_benchmarks.metric_definitions TO authenticated;
GRANT SELECT ON help_benchmarks.industry_benchmarks TO authenticated;
GRANT SELECT, INSERT ON help_benchmarks.tenant_current_metrics TO authenticated;
GRANT SELECT ON help_benchmarks.peer_groups TO authenticated;
GRANT SELECT ON help_benchmarks.comparison_reports TO authenticated;
GRANT SELECT ON help_benchmarks.top_performer_playbooks TO authenticated;

-- RLS Policies
ALTER TABLE help_benchmarks.tenant_current_metrics ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Users see own metrics" ON help_benchmarks.tenant_current_metrics
  FOR SELECT USING (tenant_id = auth.uid());
CREATE POLICY "Users insert own metrics" ON help_benchmarks.tenant_current_metrics
  FOR INSERT WITH CHECK (tenant_id = auth.uid());
