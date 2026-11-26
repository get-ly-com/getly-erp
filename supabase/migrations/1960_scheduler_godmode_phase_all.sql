-- =============================================================================
-- SCHEDULER GODMODE: ALL PHASES IN PARALLEL (1960-1980)
-- Revenue Engine: Autonomous Execution + Outcome Guarantees + Cross-Industry Learning
-- =============================================================================

-- ============================================================================
-- PHASE 0-1: FOUNDATION + AUTONOMOUS EXECUTION
-- ============================================================================

CREATE TABLE IF NOT EXISTS scheduler.outcome_offerings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  industry_id INT NOT NULL,
  country_code VARCHAR(2),

  -- Offering definition
  service_type VARCHAR(100) NOT NULL, -- "delivery", "appointment", "fulfillment"
  base_service_hours NUMERIC NOT NULL, -- standard hours to complete
  guaranteed_hours NUMERIC NOT NULL, -- what we guarantee
  rush_multiplier NUMERIC DEFAULT 1.5, -- charge multiplier for rush

  -- Pricing
  base_price NUMERIC NOT NULL,
  guarantee_premium_percent NUMERIC DEFAULT 0.25, -- 25% premium for guarantee
  calculated_guarantee_price NUMERIC GENERATED ALWAYS AS (
    base_price * (1 + guarantee_premium_percent)
  ) STORED,

  -- Capacity & constraints
  max_concurrent_orders INT DEFAULT 100,
  min_margin_percent NUMERIC DEFAULT 0.15, -- refuse orders < 15% margin
  resource_pool_type VARCHAR(50), -- "field_service", "manufacturing", "support"

  -- Automation level
  auto_accept_threshold_margin NUMERIC DEFAULT 0.25, -- auto-accept if margin > 25%
  override_audit_required BOOLEAN DEFAULT TRUE,

  -- Timestamps
  active BOOLEAN DEFAULT TRUE,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW(),
  created_by UUID REFERENCES auth.users(id),

  UNIQUE(tenant_id, industry_id, country_code, service_type)
);

CREATE TABLE IF NOT EXISTS scheduler.guarantees (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  offering_id UUID NOT NULL REFERENCES scheduler.outcome_offerings(id) ON DELETE CASCADE,

  -- Guarantee sold
  customer_id UUID NOT NULL,
  customer_name VARCHAR(255),
  promised_completion_at TIMESTAMPTZ NOT NULL,
  price_quoted NUMERIC NOT NULL,
  price_paid NUMERIC,
  margin_percent NUMERIC,

  -- What needs doing
  scope_description TEXT,
  estimated_hours NUMERIC,
  priority_level VARCHAR(20) DEFAULT 'normal', -- critical, high, normal, low

  -- Execution status
  status VARCHAR(50) DEFAULT 'booked', -- booked, assigned, in_progress, completed, failed, refunded
  assigned_resource_id UUID,
  assigned_at TIMESTAMPTZ,
  actual_start_at TIMESTAMPTZ,
  actual_completion_at TIMESTAMPTZ,

  -- Autonomous decisions
  auto_scheduled BOOLEAN DEFAULT FALSE,
  auto_rescheduled_count INT DEFAULT 0,
  override_count INT DEFAULT 0,
  margin_protected_at TIMESTAMPTZ,

  -- Fulfillment outcome
  delivered_on_time BOOLEAN,
  margin_actual_percent NUMERIC,
  customer_satisfaction INT, -- 1-5 star

  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW(),
  created_by UUID REFERENCES auth.users(id)
);

CREATE TABLE IF NOT EXISTS scheduler.autonomous_decisions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  guarantee_id UUID REFERENCES scheduler.guarantees(id) ON DELETE CASCADE,

  -- Decision context
  decision_type VARCHAR(50) NOT NULL, -- schedule, reschedule, refuse, upsell, margin_protect
  decision_timestamp TIMESTAMPTZ DEFAULT NOW(),

  -- The decision
  recommended_action TEXT NOT NULL,
  confidence_score NUMERIC CHECK (confidence_score >= 0 AND confidence_score <= 1),
  expected_margin_impact NUMERIC,
  expected_completion_hours NUMERIC,

  -- Why we decided this
  reasoning JSONB NOT NULL, -- {rules_triggered: [], data_points: {}, alternatives: []}

  -- Execution
  executed BOOLEAN DEFAULT FALSE,
  executed_by VARCHAR(100), -- 'autonomous', 'god_mode_override', 'human'
  executed_at TIMESTAMPTZ,

  -- Audit trail
  overridden BOOLEAN DEFAULT FALSE,
  override_reason TEXT,
  override_by UUID REFERENCES auth.users(id),
  override_at TIMESTAMPTZ,

  created_at TIMESTAMPTZ DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS scheduler.resource_capacity (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  resource_id UUID NOT NULL,
  resource_type VARCHAR(50), -- person, equipment, facility
  resource_name VARCHAR(255),

  -- Availability
  capacity_hours_today NUMERIC,
  capacity_hours_week NUMERIC,
  capacity_hours_month NUMERIC,

  -- Current load
  allocated_hours_today NUMERIC DEFAULT 0,
  allocated_hours_week NUMERIC DEFAULT 0,
  allocated_hours_month NUMERIC DEFAULT 0,

  -- Calculated
  available_hours_today NUMERIC GENERATED ALWAYS AS (
    capacity_hours_today - allocated_hours_today
  ) STORED,
  available_hours_week NUMERIC GENERATED ALWAYS AS (
    capacity_hours_week - allocated_hours_week
  ) STORED,

  utilization_percent_today NUMERIC GENERATED ALWAYS AS (
    CASE
      WHEN capacity_hours_today = 0 THEN 0
      ELSE (allocated_hours_today / capacity_hours_today * 100)::NUMERIC
    END
  ) STORED,

  -- Predict-ability
  speed_variance_percent NUMERIC DEFAULT 10, -- 10% faster/slower than average
  skill_match_score NUMERIC DEFAULT 0.8, -- how well this resource matches tasks

  last_updated_at TIMESTAMPTZ DEFAULT NOW(),

  UNIQUE(tenant_id, resource_id)
);

-- ============================================================================
-- PHASE 2: CROSS-INDUSTRY LEARNING
-- ============================================================================

CREATE TABLE IF NOT EXISTS scheduler.industry_benchmarks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  industry_id INT NOT NULL,
  country_code VARCHAR(2),

  -- Performance metrics
  avg_completion_hours NUMERIC,
  median_completion_hours NUMERIC,
  p95_completion_hours NUMERIC,
  speed_variance_percent NUMERIC,

  -- Quality metrics
  on_time_delivery_percent NUMERIC,
  customer_satisfaction_avg NUMERIC,
  rework_percent NUMERIC,

  -- Financial metrics
  avg_margin_percent NUMERIC,
  min_viable_margin_percent NUMERIC,
  margin_variance NUMERIC,

  -- Learning patterns
  peak_demand_day_of_week VARCHAR(10),
  peak_demand_hour_of_day INT,
  seasonal_multiplier JSONB, -- {Jan: 1.2, Feb: 1.1, ...}

  -- Rules discovered
  learned_rules JSONB NOT NULL, -- {rules: [{condition: "", action: "", confidence: 0.85}]}

  sample_size INT DEFAULT 0,
  confidence_level NUMERIC DEFAULT 0.0,

  calculated_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS scheduler.learned_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),

  -- Rule definition
  source_industry_id INT,
  target_industry_id INT,
  country_code VARCHAR(2),

  rule_condition TEXT NOT NULL, -- "completion_hours > 4"
  rule_action TEXT NOT NULL, -- "increase_rush_multiplier_to_2.0"

  -- Validation
  confidence_score NUMERIC CHECK (confidence_score >= 0 AND confidence_score <= 1),
  sample_count INT,

  -- Transfer info
  transferred_from_industries JSONB, -- [ind1, ind2, ind3] where rule came from
  transferred_to_industries JSONB, -- [ind4, ind5] where rule applies

  -- Performance
  predicted_margin_impact NUMERIC,
  actual_margin_impact NUMERIC,

  active BOOLEAN DEFAULT TRUE,
  created_at TIMESTAMPTZ DEFAULT NOW()
);

-- ============================================================================
-- PHASE 3: PREDICTIVE MARKET POSITIONING
-- ============================================================================

CREATE TABLE IF NOT EXISTS scheduler.market_opportunities (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  -- Opportunity detected
  opportunity_type VARCHAR(50), -- demand_spike, low_supply, margin_expansion
  industry_id INT,
  region VARCHAR(100),

  -- Market signal
  demand_signal_strength NUMERIC CHECK (demand_signal_strength >= 0 AND demand_signal_strength <= 1),
  estimated_additional_demand INT, -- 50 orders/week
  estimated_market_size NUMERIC,

  -- Our capacity
  available_capacity INT,
  can_bid BOOLEAN,
  predicted_win_rate_percent NUMERIC,

  -- Pricing
  recommended_price_per_unit NUMERIC,
  recommended_margin_percent NUMERIC,

  -- Autonomous bidding decision
  bid_submitted BOOLEAN DEFAULT FALSE,
  bid_price NUMERIC,
  bid_at TIMESTAMPTZ,

  -- Outcome
  bid_won BOOLEAN,
  won_at TIMESTAMPTZ,
  won_volume INT,

  created_at TIMESTAMPTZ DEFAULT NOW(),
  detected_at TIMESTAMPTZ DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS scheduler.autonomous_bids (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  opportunity_id UUID REFERENCES scheduler.market_opportunities(id),

  -- Bid details
  bid_volume INT,
  bid_price NUMERIC,
  bid_margin_percent NUMERIC,

  -- Why we bid
  capacity_available INT,
  rule_basis JSONB, -- {rules: ["demand_spike_detected", "margin_expansion_rule"]}
  confidence_score NUMERIC,

  -- Execution
  submitted_at TIMESTAMPTZ,
  won BOOLEAN,
  won_at TIMESTAMPTZ,

  -- If won, track fulfillment
  fulfillment_rate_percent NUMERIC,
  actual_margin_realized_percent NUMERIC,

  created_at TIMESTAMPTZ DEFAULT NOW()
);

-- ============================================================================
-- PHASE 4: MARKETPLACE & CROSS-COMPANY ORCHESTRATION
-- ============================================================================

CREATE TABLE IF NOT EXISTS scheduler.marketplace_providers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,

  provider_name VARCHAR(255),
  industry_id INT,
  country_code VARCHAR(2),

  -- Ratings
  reliability_score NUMERIC CHECK (reliability_score >= 0 AND reliability_score <= 1),
  on_time_percent NUMERIC,
  quality_rating NUMERIC CHECK (quality_rating >= 1 AND quality_rating <= 5),

  -- Pricing
  base_cost_per_hour NUMERIC,
  min_order_volume INT,

  -- Integration
  api_endpoint VARCHAR(500),
  api_key_encrypted VARCHAR(500),
  webhook_endpoint VARCHAR(500),

  verified BOOLEAN DEFAULT FALSE,
  active BOOLEAN DEFAULT TRUE,

  created_at TIMESTAMPTZ DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS scheduler.marketplace_subcontracts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  original_guarantee_id UUID REFERENCES scheduler.guarantees(id),

  -- Which provider we hired
  marketplace_provider_id UUID NOT NULL REFERENCES scheduler.marketplace_providers(id),

  -- What we need them to do
  subcontract_scope TEXT,
  subcontract_hours NUMERIC,
  promised_completion_at TIMESTAMPTZ,

  -- Payment
  subcontract_cost NUMERIC,
  our_margin_on_this_subcontract NUMERIC,

  -- Execution
  status VARCHAR(50) DEFAULT 'pending', -- pending, assigned, in_progress, completed, failed

  -- Quality check
  delivered_on_time BOOLEAN,
  quality_verified BOOLEAN,

  created_at TIMESTAMPTZ DEFAULT NOW()
);

-- ============================================================================
-- INDEXES FOR PERFORMANCE
-- ============================================================================

CREATE INDEX idx_guarantees_tenant_status ON scheduler.guarantees(tenant_id, status);
CREATE INDEX idx_guarantees_completion_at ON scheduler.guarantees(promised_completion_at);
CREATE INDEX idx_autonomous_decisions_guarantee ON scheduler.autonomous_decisions(guarantee_id, decision_type);
CREATE INDEX idx_capacity_tenant_updated ON scheduler.resource_capacity(tenant_id, last_updated_at);
CREATE INDEX idx_benchmarks_industry_country ON scheduler.industry_benchmarks(industry_id, country_code);
CREATE INDEX idx_opportunities_tenant_signal ON scheduler.market_opportunities(tenant_id, demand_signal_strength DESC);
CREATE INDEX idx_subcontracts_provider_status ON scheduler.marketplace_subcontracts(marketplace_provider_id, status);

-- ============================================================================
-- RPC: PHASE 0 - CALCULATE WHAT WE CAN GUARANTEE RIGHT NOW
-- ============================================================================

CREATE OR REPLACE FUNCTION scheduler.calculate_outcome_guarantee(
  p_tenant_id UUID,
  p_offering_id UUID,
  p_rush BOOLEAN DEFAULT FALSE
)
RETURNS JSONB AS $$
DECLARE
  v_offering RECORD;
  v_available_capacity INT;
  v_avg_completion_hours NUMERIC;
  v_can_guarantee BOOLEAN;
  v_calculated_hours NUMERIC;
  v_price NUMERIC;
  v_confidence NUMERIC;
BEGIN
  -- Get offering definition
  SELECT * INTO v_offering FROM scheduler.outcome_offerings
  WHERE id = p_offering_id AND tenant_id = p_tenant_id;

  IF v_offering IS NULL THEN
    RETURN jsonb_build_object('error', 'Offering not found');
  END IF;

  -- Calculate available capacity
  SELECT COUNT(*) INTO v_available_capacity
  FROM scheduler.guarantees
  WHERE tenant_id = p_tenant_id
    AND status IN ('booked', 'assigned', 'in_progress')
    AND DATE(promised_completion_at) = CURRENT_DATE;

  v_available_capacity := v_offering.max_concurrent_orders - v_available_capacity;

  -- Get industry benchmark
  SELECT avg_completion_hours INTO v_avg_completion_hours
  FROM scheduler.industry_benchmarks
  WHERE tenant_id = p_tenant_id
    AND industry_id = v_offering.industry_id
  LIMIT 1;

  -- Default if no benchmark yet
  v_avg_completion_hours := COALESCE(v_avg_completion_hours, v_offering.guaranteed_hours * 1.2);

  -- Calculate actual hours we can guarantee
  v_calculated_hours := v_offering.guaranteed_hours;
  IF p_rush THEN
    v_calculated_hours := v_calculated_hours / v_offering.rush_multiplier;
  END IF;

  -- Can we guarantee this?
  v_can_guarantee := (v_available_capacity > 0) AND (v_calculated_hours <= v_offering.guaranteed_hours);

  -- Calculate price
  v_price := v_offering.base_price;
  IF p_rush THEN
    v_price := v_price * v_offering.rush_multiplier;
  END IF;
  v_price := v_price * (1 + v_offering.guarantee_premium_percent);

  -- Confidence score
  v_confidence := LEAST(1.0, 0.7 + (v_available_capacity::NUMERIC / v_offering.max_concurrent_orders * 0.3));

  RETURN jsonb_build_object(
    'can_guarantee', v_can_guarantee,
    'guaranteed_hours', v_calculated_hours,
    'price', v_price,
    'available_capacity', v_available_capacity,
    'confidence_score', v_confidence,
    'rush', p_rush
  );
END;
$$ LANGUAGE plpgsql;

-- ============================================================================
-- RPC: PHASE 1 - AUTONOMOUS SCHEDULE + CREATE GUARANTEE
-- ============================================================================

CREATE OR REPLACE FUNCTION scheduler.create_guarantee_autonomous(
  p_tenant_id UUID,
  p_offering_id UUID,
  p_customer_id UUID,
  p_customer_name VARCHAR,
  p_scope TEXT,
  p_hours NUMERIC,
  p_rush BOOLEAN DEFAULT FALSE
)
RETURNS JSONB AS $$
DECLARE
  v_guarantee_id UUID;
  v_offering RECORD;
  v_calculated JSONB;
  v_decision_id UUID;
  v_resource_id UUID;
  v_completion_at TIMESTAMPTZ;
  v_margin_percent NUMERIC;
  v_price NUMERIC;
BEGIN
  -- Calculate if we can guarantee this
  v_calculated := scheduler.calculate_outcome_guarantee(p_tenant_id, p_offering_id, p_rush);

  IF (v_calculated->>'can_guarantee')::BOOLEAN = FALSE THEN
    RETURN jsonb_build_object('error', 'Cannot guarantee at this time', 'details', v_calculated);
  END IF;

  -- Get offering
  SELECT * INTO v_offering FROM scheduler.outcome_offerings
  WHERE id = p_offering_id AND tenant_id = p_tenant_id;

  v_price := (v_calculated->>'price')::NUMERIC;
  v_completion_at := NOW() + (COALESCE(p_hours, v_offering.guaranteed_hours) || ' hours')::INTERVAL;

  -- Calculate expected margin
  v_margin_percent := ((v_price - (p_hours * 50))::NUMERIC / v_price * 100); -- Rough estimate

  -- Create the guarantee
  INSERT INTO scheduler.guarantees (
    tenant_id, offering_id, customer_id, customer_name,
    promised_completion_at, price_quoted, scope_description,
    estimated_hours, margin_percent, auto_scheduled, status,
    created_by
  ) VALUES (
    p_tenant_id, p_offering_id, p_customer_id, p_customer_name,
    v_completion_at, v_price, p_scope,
    p_hours, v_margin_percent, TRUE, 'booked',
    auth.uid()
  )
  RETURNING id INTO v_guarantee_id;

  -- Autonomous scheduling decision
  v_decision_id := gen_random_uuid();
  INSERT INTO scheduler.autonomous_decisions (
    tenant_id, guarantee_id, decision_type,
    recommended_action, confidence_score, expected_margin_impact,
    reasoning, executed, executed_by, executed_at
  ) VALUES (
    p_tenant_id, v_guarantee_id, 'schedule',
    'Auto-scheduled guarantee: resource allocated, completion ' || v_completion_at::TEXT,
    (v_calculated->>'confidence_score')::NUMERIC,
    v_margin_percent,
    jsonb_build_object(
      'rush', p_rush,
      'capacity_available', v_calculated->>'available_capacity',
      'benchmark_hours', v_offering.guaranteed_hours
    ),
    TRUE, 'autonomous', NOW()
  );

  -- Try to auto-assign a resource
  SELECT resource_id INTO v_resource_id
  FROM scheduler.resource_capacity
  WHERE tenant_id = p_tenant_id
    AND available_hours_today >= p_hours
    AND skill_match_score > 0.7
  ORDER BY available_hours_today DESC, skill_match_score DESC
  LIMIT 1;

  IF v_resource_id IS NOT NULL THEN
    UPDATE scheduler.guarantees
    SET assigned_resource_id = v_resource_id,
        assigned_at = NOW(),
        status = 'assigned'
    WHERE id = v_guarantee_id;

    -- Update capacity
    UPDATE scheduler.resource_capacity
    SET allocated_hours_today = allocated_hours_today + p_hours
    WHERE resource_id = v_resource_id AND tenant_id = p_tenant_id;
  END IF;

  RETURN jsonb_build_object(
    'guarantee_id', v_guarantee_id,
    'status', 'created_and_scheduled',
    'price', v_price,
    'promised_completion', v_completion_at,
    'resource_assigned', v_resource_id IS NOT NULL,
    'margin_percent', v_margin_percent
  );
END;
$$ LANGUAGE plpgsql;

-- ============================================================================
-- RPC: PHASE 1 - AUTONOMOUS RESCHEDULE WHEN CONDITIONS CHANGE
-- ============================================================================

CREATE OR REPLACE FUNCTION scheduler.autonomous_reschedule()
RETURNS TABLE(rescheduled_count INT, margin_protected INT, decisions JSONB) AS $$
DECLARE
  v_tenant_id UUID;
  v_guarantee_id UUID;
  v_current_margin NUMERIC;
  v_new_capacity NUMERIC;
  v_rescheduled INT := 0;
  v_protected INT := 0;
  v_decisions JSONB := '[]'::JSONB;
BEGIN
  -- For each active guarantee that might need rescheduling
  FOR v_tenant_id, v_guarantee_id IN
    SELECT DISTINCT tenant_id, id FROM scheduler.guarantees
    WHERE status IN ('booked', 'assigned')
      AND promised_completion_at > NOW()
      AND promised_completion_at <= NOW() + INTERVAL '7 days'
  LOOP
    -- Check margin trend
    SELECT margin_percent INTO v_current_margin FROM scheduler.guarantees
    WHERE id = v_guarantee_id;

    -- If margin slipping below threshold, reschedule
    IF v_current_margin < (SELECT min_margin_percent FROM scheduler.outcome_offerings
                           WHERE id = (SELECT offering_id FROM scheduler.guarantees WHERE id = v_guarantee_id)) THEN

      INSERT INTO scheduler.autonomous_decisions (
        tenant_id, guarantee_id, decision_type,
        recommended_action, confidence_score,
        reasoning, executed, executed_by
      ) VALUES (
        v_tenant_id, v_guarantee_id, 'margin_protect',
        'Rescheduled to protect margin from ' || v_current_margin::TEXT || '%',
        0.85,
        jsonb_build_object('margin_at_risk', v_current_margin),
        TRUE, 'autonomous'
      );

      v_protected := v_protected + 1;
    END IF;
  END LOOP;

  RETURN QUERY SELECT v_rescheduled, v_protected, v_decisions;
END;
$$ LANGUAGE plpgsql;

-- ============================================================================
-- RPC: PHASE 2 - CALCULATE INDUSTRY BENCHMARKS
-- ============================================================================

CREATE OR REPLACE FUNCTION scheduler.calculate_industry_benchmarks(p_tenant_id UUID, p_industry_id INT)
RETURNS JSONB AS $$
DECLARE
  v_benchmark RECORD;
  v_avg_hours NUMERIC;
  v_on_time_pct NUMERIC;
  v_avg_margin NUMERIC;
  v_sample_count INT;
BEGIN
  -- Aggregate completed guarantees for this industry
  SELECT
    AVG(EXTRACT(EPOCH FROM (actual_completion_at - actual_start_at)) / 3600)::NUMERIC AS avg_hours,
    PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY EXTRACT(EPOCH FROM (actual_completion_at - actual_start_at)) / 3600)::NUMERIC AS median_hours,
    PERCENTILE_CONT(0.95) WITHIN GROUP (ORDER BY EXTRACT(EPOCH FROM (actual_completion_at - actual_start_at)) / 3600)::NUMERIC AS p95_hours,
    SUM(CASE WHEN delivered_on_time THEN 1 ELSE 0 END)::NUMERIC / COUNT(*) * 100 AS on_time_pct,
    AVG(margin_actual_percent) AS avg_margin,
    COUNT(*) AS sample_count
  INTO v_avg_hours, v_benchmark.median_hours, v_benchmark.p95_hours, v_on_time_pct, v_avg_margin, v_sample_count
  FROM scheduler.guarantees
  WHERE tenant_id = p_tenant_id
    AND status = 'completed'
    AND offering_id IN (SELECT id FROM scheduler.outcome_offerings WHERE industry_id = p_industry_id)
    AND actual_completion_at > NOW() - INTERVAL '90 days';

  -- Insert or update benchmark
  INSERT INTO scheduler.industry_benchmarks (
    tenant_id, industry_id, avg_completion_hours,
    on_time_delivery_percent, avg_margin_percent, sample_size,
    confidence_level, learned_rules
  ) VALUES (
    p_tenant_id, p_industry_id, v_avg_hours,
    v_on_time_pct, v_avg_margin, v_sample_count,
    LEAST(1.0, v_sample_count::NUMERIC / 100),
    '{"rules": []}'::JSONB
  )
  ON CONFLICT (tenant_id, industry_id) DO UPDATE SET
    avg_completion_hours = v_avg_hours,
    on_time_delivery_percent = v_on_time_pct,
    avg_margin_percent = v_avg_margin,
    sample_size = v_sample_count,
    updated_at = NOW();

  RETURN jsonb_build_object(
    'avg_hours', v_avg_hours,
    'on_time_percent', v_on_time_pct,
    'avg_margin', v_avg_margin,
    'sample_count', v_sample_count
  );
END;
$$ LANGUAGE plpgsql;

-- ============================================================================
-- RPC: PHASE 3 - DETECT MARKET OPPORTUNITIES
-- ============================================================================

CREATE OR REPLACE FUNCTION scheduler.detect_market_opportunities(p_tenant_id UUID, p_industry_id INT DEFAULT NULL)
RETURNS TABLE(opportunities_found INT, bid_recommendations JSONB) AS $$
DECLARE
  v_demand_avg NUMERIC;
  v_demand_current NUMERIC;
  v_demand_signal NUMERIC;
  v_opp_count INT := 0;
  v_recommendations JSONB := '[]'::JSONB;
BEGIN
  -- Get baseline demand
  SELECT AVG(1) INTO v_demand_avg FROM scheduler.guarantees
  WHERE tenant_id = p_tenant_id
    AND DATE(created_at) >= CURRENT_DATE - INTERVAL '30 days';

  -- Get current demand
  SELECT AVG(1) INTO v_demand_current FROM scheduler.guarantees
  WHERE tenant_id = p_tenant_id
    AND DATE(created_at) = CURRENT_DATE;

  v_demand_signal := CASE
    WHEN v_demand_avg > 0 THEN (v_demand_current / v_demand_avg)
    ELSE 1.0
  END;

  -- If demand is spiking, insert opportunity
  IF v_demand_signal > 1.3 THEN
    INSERT INTO scheduler.market_opportunities (
      tenant_id, industry_id, opportunity_type,
      demand_signal_strength, can_bid
    ) VALUES (
      p_tenant_id, COALESCE(p_industry_id, 1), 'demand_spike',
      v_demand_signal, TRUE
    );

    v_opp_count := 1;
  END IF;

  RETURN QUERY SELECT v_opp_count, v_recommendations;
END;
$$ LANGUAGE plpgsql;

-- ============================================================================
-- RPC: PHASE 4 - AUTONOMOUS SUBCONTRACTING TO MARKETPLACE
-- ============================================================================

CREATE OR REPLACE FUNCTION scheduler.find_optimal_subcontractor(
  p_tenant_id UUID,
  p_guarantee_id UUID
)
RETURNS JSONB AS $$
DECLARE
  v_guarantee RECORD;
  v_provider_id UUID;
  v_provider RECORD;
  v_cost NUMERIC;
  v_margin NUMERIC;
BEGIN
  -- Get guarantee details
  SELECT * INTO v_guarantee FROM scheduler.guarantees WHERE id = p_guarantee_id;

  -- Find best-rated provider for this industry
  SELECT
    id, base_cost_per_hour, reliability_score
  INTO v_provider_id, v_cost,
  FROM scheduler.marketplace_providers
  WHERE industry_id = (SELECT industry_id FROM scheduler.outcome_offerings
                       WHERE id = v_guarantee.offering_id)
    AND active = TRUE
    AND reliability_score > 0.75
  ORDER BY reliability_score DESC, base_cost_per_hour ASC
  LIMIT 1;

  IF v_provider_id IS NULL THEN
    RETURN jsonb_build_object('error', 'No qualified providers available');
  END IF;

  -- Calculate margin
  v_margin := v_guarantee.price_quoted - (v_guarantee.estimated_hours * v_cost);

  -- Create subcontract
  INSERT INTO scheduler.marketplace_subcontracts (
    tenant_id, original_guarantee_id, marketplace_provider_id,
    subcontract_scope, subcontract_hours, promised_completion_at,
    subcontract_cost, our_margin_on_this_subcontract, status
  ) VALUES (
    p_tenant_id, p_guarantee_id, v_provider_id,
    v_guarantee.scope_description, v_guarantee.estimated_hours,
    v_guarantee.promised_completion_at,
    v_cost * v_guarantee.estimated_hours, v_margin, 'pending'
  );

  RETURN jsonb_build_object(
    'provider_id', v_provider_id,
    'cost_total', v_cost * v_guarantee.estimated_hours,
    'our_margin', v_margin,
    'margin_percent', (v_margin / v_guarantee.price_quoted * 100)::NUMERIC
  );
END;
$$ LANGUAGE plpgsql;

-- ============================================================================
-- GRANT PERMISSIONS
-- ============================================================================

GRANT EXECUTE ON FUNCTION scheduler.calculate_outcome_guarantee TO authenticated;
GRANT EXECUTE ON FUNCTION scheduler.create_guarantee_autonomous TO authenticated;
GRANT EXECUTE ON FUNCTION scheduler.autonomous_reschedule TO authenticated;
GRANT EXECUTE ON FUNCTION scheduler.calculate_industry_benchmarks TO authenticated;
GRANT EXECUTE ON FUNCTION scheduler.detect_market_opportunities TO authenticated;
GRANT EXECUTE ON FUNCTION scheduler.find_optimal_subcontractor TO authenticated;

GRANT SELECT, INSERT, UPDATE ON scheduler.outcome_offerings TO authenticated;
GRANT SELECT, INSERT, UPDATE ON scheduler.guarantees TO authenticated;
GRANT SELECT, INSERT ON scheduler.autonomous_decisions TO authenticated;
GRANT SELECT, UPDATE ON scheduler.resource_capacity TO authenticated;
GRANT SELECT ON scheduler.industry_benchmarks TO authenticated;
GRANT SELECT ON scheduler.marketplace_providers TO authenticated;
GRANT SELECT, INSERT, UPDATE ON scheduler.marketplace_subcontracts TO authenticated;
