-- Phase 4: Geopolitical Risk Reference Data
-- Global risk tracking for countries and regions affecting supply chains

CREATE TABLE supply_chain.geopolitical_risk_index (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),

  -- Location identifier
  country_code text NOT NULL,
  country_name text NOT NULL,
  region text,

  -- Risk assessment
  current_risk_score numeric NOT NULL CHECK (current_risk_score >= 0 AND current_risk_score <= 100),
  risk_category text NOT NULL CHECK (risk_category IN ('political', 'security', 'trade', 'sanctions', 'conflict', 'environmental', 'regulatory')),

  -- Time horizon
  assessment_date date NOT NULL,
  valid_until date NOT NULL,

  -- Details
  risk_description text,
  affected_industries text[], -- array of industry codes
  expected_impact text CHECK (expected_impact IN ('low', 'medium', 'high', 'critical')),

  -- Tariff and trade information
  tariff_changes jsonb DEFAULT '{}'::jsonb, -- { from_country: [changes...] }
  trade_restrictions jsonb DEFAULT '{}'::jsonb,

  -- Source
  source text DEFAULT 'analyst',
  confidence_score numeric DEFAULT 0.5 CHECK (confidence_score >= 0 AND confidence_score <= 1),

  metadata jsonb DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  UNIQUE(country_code, risk_category, assessment_date)
);

CREATE INDEX idx_geopolitical_country ON supply_chain.geopolitical_risk_index(country_code);
CREATE INDEX idx_geopolitical_risk_score ON supply_chain.geopolitical_risk_index(current_risk_score DESC);
CREATE INDEX idx_geopolitical_category ON supply_chain.geopolitical_risk_index(risk_category);
CREATE INDEX idx_geopolitical_date ON supply_chain.geopolitical_risk_index(assessment_date DESC);

-- Port congestion monitoring
CREATE TABLE supply_chain.port_congestion_index (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),

  port_code text NOT NULL,
  port_name text NOT NULL,
  country_code text NOT NULL,

  congestion_date date NOT NULL,
  congestion_percent numeric NOT NULL CHECK (congestion_percent >= 0 AND congestion_percent <= 100),
  congestion_level text NOT NULL CHECK (congestion_level IN ('low', 'moderate', 'high', 'severe')),

  -- Delay estimates (in days)
  avg_vessel_delay_days numeric,
  expected_wait_days numeric,

  -- Capacity info
  total_containers_waiting integer,
  average_container_dwell_time_hours numeric,

  -- Trend
  trend text DEFAULT 'stable' CHECK (trend IN ('improving', 'stable', 'worsening')),

  source text DEFAULT 'port_authority',
  created_at timestamptz NOT NULL DEFAULT now(),

  UNIQUE(port_code, congestion_date)
);

CREATE INDEX idx_port_congestion_code ON supply_chain.port_congestion_index(port_code);
CREATE INDEX idx_port_congestion_date ON supply_chain.port_congestion_index(congestion_date DESC);
CREATE INDEX idx_port_congestion_level ON supply_chain.port_congestion_index(congestion_level);

-- Currency volatility tracking
CREATE TABLE supply_chain.currency_volatility_index (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),

  currency_pair text NOT NULL, -- e.g., 'USD/CNY', 'EUR/GBP'
  base_currency text NOT NULL,
  quote_currency text NOT NULL,

  record_date date NOT NULL,

  -- Rate data
  current_rate numeric NOT NULL,
  previous_rate numeric,

  -- Volatility metrics
  volatility_7d numeric,
  volatility_30d numeric,
  volatility_90d numeric,

  -- Movement
  change_percent numeric,

  -- Trend
  trend text DEFAULT 'stable' CHECK (trend IN ('appreciating', 'stable', 'depreciating')),

  source text DEFAULT 'market_data',
  created_at timestamptz NOT NULL DEFAULT now(),

  UNIQUE(currency_pair, record_date)
);

CREATE INDEX idx_currency_pair ON supply_chain.currency_volatility_index(currency_pair);
CREATE INDEX idx_currency_date ON supply_chain.currency_volatility_index(record_date DESC);
CREATE INDEX idx_currency_volatility ON supply_chain.currency_volatility_index(volatility_30d DESC);

-- Grant access
GRANT SELECT, INSERT, UPDATE ON supply_chain.geopolitical_risk_index TO authenticated;
GRANT SELECT, INSERT, UPDATE ON supply_chain.port_congestion_index TO authenticated;
GRANT SELECT, INSERT, UPDATE ON supply_chain.currency_volatility_index TO authenticated;
