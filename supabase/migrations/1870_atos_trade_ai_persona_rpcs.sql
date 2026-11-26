-- ATOS Phase 2: Trade-Specific AI Co-Pilot RPCs
-- Migration 1870: Industry AI personas, decision logic, trade-specific expertise

-- Table: Trade AI Personas (Knowledge Base)
CREATE TABLE IF NOT EXISTS core.atos_trade_ai_personas (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  trade_id int NOT NULL REFERENCES core.trades(id) ON DELETE CASCADE,

  -- Persona Identity
  persona_name text NOT NULL,
  persona_description text,

  -- Knowledge Bases
  country_rules jsonb NOT NULL DEFAULT '{}', -- { "GB": {tax_rules, compliance, labor}, "US": {...}, ...}
  pricing_logic jsonb NOT NULL DEFAULT '{}', -- How to calculate prices in this trade
  decision_trees jsonb NOT NULL DEFAULT '{}', -- Complex if-then logic
  compliance_checklist jsonb NOT NULL DEFAULT '{}', -- What to file in each country

  -- ML/AI Model References
  ml_model_id text, -- Reference to trained model
  feature_importance jsonb, -- { "factor1": 0.3, "factor2": 0.25, ... }

  -- Metadata
  is_active bool DEFAULT true,
  trained_at timestamp WITH TIME ZONE,
  created_at timestamp WITH TIME ZONE DEFAULT now(),
  updated_at timestamp WITH TIME ZONE DEFAULT now(),

  UNIQUE(trade_id)
);

CREATE INDEX IF NOT EXISTS idx_trade_personas_active
  ON core.atos_trade_ai_personas(trade_id, is_active);

ALTER TABLE core.atos_trade_ai_personas ENABLE ROW LEVEL SECURITY;

COMMENT ON TABLE core.atos_trade_ai_personas IS 'ATOS Phase 2: Trade-specific AI personas. Each trade has a dedicated AI that knows all rules, pricing logic, and decision trees.';


-- Table: Trade Scenarios (Common Situations & How to Handle Them)
CREATE TABLE IF NOT EXISTS core.atos_trade_scenarios (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  trade_id int NOT NULL REFERENCES core.trades(id) ON DELETE CASCADE,

  scenario_name text NOT NULL,
  scenario_description text,
  scenario_triggers jsonb NOT NULL, -- Conditions that activate this

  -- Decision Framework
  options jsonb NOT NULL, -- [{option: "...", pros: [], cons: [], revenue_impact: 450, time_saved: 60}]
  recommended_option_index int,
  recommendation_reasoning text,

  -- Success Metrics
  historical_success_rate numeric(3,2),
  times_encountered int DEFAULT 0,

  -- Metadata
  is_active bool DEFAULT true,
  created_at timestamp WITH TIME ZONE DEFAULT now(),

  UNIQUE(trade_id, scenario_name)
);

CREATE INDEX IF NOT EXISTS idx_trade_scenarios_active
  ON core.atos_trade_scenarios(trade_id, is_active);

ALTER TABLE core.atos_trade_scenarios ENABLE ROW LEVEL SECURITY;

COMMENT ON TABLE core.atos_trade_scenarios IS 'ATOS Phase 2: Common scenarios for each trade (e.g., "Emergency job + overbooked crew"). Scenarios have predefined decision options and recommendations.';


-- Table: Trade Benchmarks (Cross-Company Performance Data)
CREATE TABLE IF NOT EXISTS core.atos_trade_benchmarks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  trade_id int NOT NULL REFERENCES core.trades(id) ON DELETE CASCADE,
  country_code text NOT NULL,

  metric_name text NOT NULL,
  metric_description text,

  -- Percentile Distribution
  p50_value numeric,
  p75_value numeric,
  p90_value numeric,
  avg_value numeric,

  -- Company's Position
  your_value numeric,
  your_percentile numeric(3,2),
  your_rank_position int,

  -- Opportunity
  next_tier_value numeric,
  improvement_potential numeric(3,2), -- Percent increase to reach next tier

  updated_at timestamp WITH TIME ZONE DEFAULT now(),

  UNIQUE(trade_id, country_code, metric_name)
);

CREATE INDEX IF NOT EXISTS idx_benchmarks_trade_country
  ON core.atos_trade_benchmarks(trade_id, country_code);

ALTER TABLE core.atos_trade_benchmarks ENABLE ROW LEVEL SECURITY;

COMMENT ON TABLE core.atos_trade_benchmarks IS 'ATOS Phase 3: Cross-company benchmarks for each trade. Shows how you compare to peers and opportunities to improve.';


-- RPC: Get Trade AI Persona Summary
CREATE OR REPLACE FUNCTION core.atos_get_trade_ai_persona(p_trade_id int)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_persona RECORD;
  v_scenarios jsonb;
  v_benchmarks jsonb;
  v_response jsonb;
BEGIN
  -- Get persona
  SELECT * INTO v_persona
  FROM core.atos_trade_ai_personas
  WHERE trade_id = p_trade_id AND is_active = true;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'No active AI persona for trade %', p_trade_id;
  END IF;

  -- Get active scenarios
  SELECT jsonb_agg(jsonb_build_object(
    'id', id,
    'name', scenario_name,
    'options_count', jsonb_array_length(options),
    'success_rate', historical_success_rate
  ))
  INTO v_scenarios
  FROM core.atos_trade_scenarios
  WHERE trade_id = p_trade_id AND is_active = true;

  -- Get benchmark summary
  SELECT jsonb_agg(jsonb_build_object(
    'metric', metric_name,
    'your_value', your_value,
    'peer_avg', avg_value,
    'your_percentile', your_percentile,
    'improvement_potential', improvement_potential
  ))
  INTO v_benchmarks
  FROM core.atos_trade_benchmarks
  WHERE trade_id = p_trade_id
  ORDER BY improvement_potential DESC
  LIMIT 10;

  v_response := jsonb_build_object(
    'persona_name', v_persona.persona_name,
    'persona_description', v_persona.persona_description,
    'scenarios_active', COALESCE(v_scenarios, '[]'::jsonb),
    'benchmarks', COALESCE(v_benchmarks, '[]'::jsonb),
    'trained_at', v_persona.trained_at
  );

  RETURN v_response;
END;
$$;

COMMENT ON FUNCTION core.atos_get_trade_ai_persona(int) IS 'Get summary of trade AI persona: active scenarios, benchmarks, and expertise.';


-- RPC: Get Pricing Recommendation
CREATE OR REPLACE FUNCTION core.atos_get_pricing_recommendation(
  p_tenant_id uuid,
  p_trade_id int,
  p_service_type text,
  p_customer_data jsonb DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_persona RECORD;
  v_pricing_logic jsonb;
  v_base_price numeric;
  v_recommended_price numeric;
  v_market_avg numeric;
  v_your_percentile numeric;
BEGIN
  -- Get trade persona pricing logic
  SELECT pricing_logic INTO v_pricing_logic
  FROM core.atos_trade_ai_personas
  WHERE trade_id = p_trade_id;

  -- Get benchmark pricing for this service type
  SELECT avg_value, your_percentile INTO v_market_avg, v_your_percentile
  FROM core.atos_trade_benchmarks
  WHERE trade_id = p_trade_id
    AND metric_name = 'hourly_rate'
    AND country_code = (SELECT country FROM core.companies WHERE id = p_tenant_id);

  -- Calculate recommended price
  v_base_price := COALESCE(v_market_avg, 50);

  -- Pricing strategy based on percentile
  v_recommended_price := CASE
    WHEN v_your_percentile < 0.5 THEN v_base_price * 1.15 -- Increase if below average
    WHEN v_your_percentile > 0.75 THEN v_base_price * 0.95 -- Slight decrease if top tier
    ELSE v_base_price * 1.05
  END;

  RETURN jsonb_build_object(
    'recommended_price', ROUND(v_recommended_price::numeric, 2),
    'your_current_price', COALESCE((v_pricing_logic->>'current_rate')::numeric, v_base_price),
    'market_average', v_market_avg,
    'price_increase_potential', ROUND(((v_recommended_price - COALESCE((v_pricing_logic->>'current_rate')::numeric, v_base_price)) / COALESCE((v_pricing_logic->>'current_rate')::numeric, v_base_price) * 100)::numeric, 2),
    'your_percentile', v_your_percentile,
    'reasoning', CASE
      WHEN v_your_percentile < 0.5 THEN 'You''re below market average - increase price to capture more value'
      WHEN v_your_percentile > 0.75 THEN 'You''re in top tier - slight reduction could increase volume'
      ELSE 'Your pricing is aligned with market'
    END
  );
END;
$$;

COMMENT ON FUNCTION core.atos_get_pricing_recommendation(uuid, int, text, jsonb) IS 'Get AI pricing recommendation for a service based on trade benchmarks and market data.';


-- Seed Trade AI Personas for major trades
INSERT INTO core.atos_trade_ai_personas (
  trade_id, persona_name, persona_description,
  pricing_logic, country_rules
)
SELECT
  id,
  CONCAT(trade_name, ' AI Co-Pilot'),
  CONCAT('Expert AI assistant for ', trade_name, ' businesses. Knows all regulations, pricing strategies, and best practices.'),
  jsonb_build_object(
    'strategy', 'hourly_rate_based',
    'current_rate', 75,
    'markup_on_materials', 1.5,
    'rush_charge_multiplier', 1.5
  ),
  jsonb_build_object(
    'GB', jsonb_build_object(
      'tax_rate', 0.20,
      'payroll_tax', 0.15,
      'annual_filing_deadline', '01-31'
    ),
    'US', jsonb_build_object(
      'tax_rate', 0.21,
      'state_variations', true
    ),
    'AE', jsonb_build_object(
      'vat_rate', 0.05,
      'employment_law', 'UAE Labor Law'
    )
  )
FROM core.trades
WHERE trade_code IN ('plumbing', 'electrical', 'construction', 'cleaning', 'hvac')
  AND id NOT IN (SELECT trade_id FROM core.atos_trade_ai_personas)
LIMIT 20;
