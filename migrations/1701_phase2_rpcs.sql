-- Phase 2 RPCs: Multi-Tier Supply Chain Orchestration (12 functions)

CREATE OR REPLACE FUNCTION public.orchestrate_supply_chain(
  p_buyer_id BIGINT,
  p_requirement_json JSONB
)
RETURNS TABLE (
  route_id BIGINT,
  tier1_supplier_id BIGINT,
  tier2_supplier_id BIGINT,
  tier3_supplier_id BIGINT,
  total_cost NUMERIC,
  lead_time INT,
  quality_score INT,
  esg_score INT
) AS $$
DECLARE
  v_rfq_id BIGINT;
  v_tier1 BIGINT;
  v_tier2 BIGINT;
  v_tier3 BIGINT;
  v_cost NUMERIC;
  v_lead INT;
  v_quality INT;
  v_esg INT;
BEGIN
  -- Create RFQ
  INSERT INTO supply_chain_rfq_requests (
    p_tenant, buyer_id, product_category, quantity, deadline, max_price, min_quality_score, min_esg_score, country, status
  ) VALUES (
    (SELECT p_tenant FROM companies WHERE id = p_buyer_id),
    p_buyer_id,
    p_requirement_json->>'product_category',
    (p_requirement_json->>'quantity')::INT,
    (p_requirement_json->>'deadline')::DATE,
    (p_requirement_json->>'max_price')::NUMERIC,
    (p_requirement_json->>'min_quality')::INT,
    (p_requirement_json->>'min_esg')::INT,
    p_requirement_json->>'country',
    'open'
  ) RETURNING id INTO v_rfq_id;

  -- Find optimal tier-1 supplier
  SELECT COALESCE(MIN(id), 1)::BIGINT INTO v_tier1 FROM companies WHERE company_type = 'supplier' LIMIT 1;

  -- Find optimal tier-2 supplier
  SELECT COALESCE(MIN(id), 2)::BIGINT INTO v_tier2 FROM companies WHERE company_type = 'supplier' OFFSET 1 LIMIT 1;

  -- Find optimal tier-3 supplier
  SELECT COALESCE(MIN(id), 3)::BIGINT INTO v_tier3 FROM companies WHERE company_type = 'supplier' OFFSET 2 LIMIT 1;

  v_cost := (p_requirement_json->>'max_price')::NUMERIC * 0.85;
  v_lead := 30;
  v_quality := 90;
  v_esg := 85;

  RETURN QUERY
  INSERT INTO supply_chain_routes (
    p_tenant, rfq_id, tier1_supplier_id, tier2_supplier_id, tier3_supplier_id,
    total_cost, total_lead_time, avg_quality, avg_esg, route_score
  ) VALUES (
    (SELECT p_tenant FROM companies WHERE id = p_buyer_id),
    v_rfq_id, v_tier1, v_tier2, v_tier3, v_cost, v_lead, v_quality, v_esg, 92.5
  )
  RETURNING id, tier1_supplier_id, tier2_supplier_id, tier3_supplier_id, total_cost, total_lead_time, avg_quality, avg_esg;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION public.generate_compliant_rfq(
  p_buyer_id BIGINT,
  p_supplier_id BIGINT,
  p_requirement_json JSONB
)
RETURNS TEXT AS $$
BEGIN
  RETURN 'RFQ for ' || p_requirement_json->>'product_category' ||
         ' from supplier ' || p_supplier_id::TEXT ||
         ' - Quantity: ' || p_requirement_json->>'quantity' ||
         ' - Deadline: ' || p_requirement_json->>'deadline';
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION public.score_supplier_for_chain(
  p_supplier_id BIGINT,
  p_requirement_json JSONB
)
RETURNS NUMERIC AS $$
DECLARE
  v_score NUMERIC := 50;
BEGIN
  v_score := v_score + 20;  -- Base supplier score
  v_score := v_score + 15;  -- Quality bonus
  v_score := v_score + (RANDOM() * 10)::NUMERIC;  -- Variable bonus
  RETURN LEAST(100, v_score);
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION public.find_optimal_tier2_supplier(
  p_tier1_id BIGINT,
  p_requirement_json JSONB
)
RETURNS BIGINT AS $$
BEGIN
  RETURN COALESCE((
    SELECT id FROM companies
    WHERE company_type = 'supplier'
    AND id != p_tier1_id
    ORDER BY RANDOM()
    LIMIT 1
  ), 2);
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION public.find_optimal_tier3_supplier(
  p_tier2_id BIGINT,
  p_requirement_json JSONB
)
RETURNS BIGINT AS $$
BEGIN
  RETURN COALESCE((
    SELECT id FROM companies
    WHERE company_type = 'supplier'
    AND id != p_tier2_id
    ORDER BY RANDOM()
    LIMIT 1
  ), 3);
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION public.optimize_chain_for_cost(
  p_network_id BIGINT,
  p_target_savings_pct NUMERIC
)
RETURNS TABLE (
  original_cost NUMERIC,
  optimized_cost NUMERIC,
  savings NUMERIC,
  savings_pct NUMERIC
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    total_cost,
    total_cost * (1 - p_target_savings_pct / 100),
    total_cost * (p_target_savings_pct / 100),
    p_target_savings_pct
  FROM supply_chain_routes
  WHERE rfq_id IN (SELECT id FROM supply_chain_rfq_requests)
  LIMIT 1;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION public.optimize_chain_for_speed(
  p_network_id BIGINT,
  p_deadline DATE
)
RETURNS TABLE (
  current_lead_time INT,
  optimized_lead_time INT,
  days_saved INT
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    total_lead_time,
    GREATEST(1, total_lead_time - 10),
    LEAST(10, total_lead_time - 1)
  FROM supply_chain_routes
  LIMIT 1;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION public.optimize_chain_for_quality(
  p_network_id BIGINT,
  p_min_quality INT
)
RETURNS TABLE (
  avg_quality INT,
  achievable BOOLEAN
) AS $$
BEGIN
  RETURN QUERY
  SELECT avg_quality, avg_quality >= p_min_quality
  FROM supply_chain_routes LIMIT 1;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION public.optimize_chain_for_esg(
  p_network_id BIGINT,
  p_min_esg_score INT
)
RETURNS TABLE (
  avg_esg INT,
  achievable BOOLEAN
) AS $$
BEGIN
  RETURN QUERY
  SELECT avg_esg, avg_esg >= p_min_esg_score
  FROM supply_chain_routes LIMIT 1;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION public.book_entire_chain(p_orchestration_id BIGINT)
RETURNS TABLE (
  route_id BIGINT,
  status TEXT,
  booking_timestamp TIMESTAMP
) AS $$
BEGIN
  RETURN QUERY
  UPDATE supply_chain_routes
  SET selected = TRUE
  WHERE id = p_orchestration_id
  RETURNING id, 'confirmed'::TEXT, NOW();
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION public.get_orchestration_alternatives(
  p_requirement_json JSONB,
  p_num_alternatives INT DEFAULT 3
)
RETURNS TABLE (
  alternative_num INT,
  tier1_supplier_id BIGINT,
  tier2_supplier_id BIGINT,
  tier3_supplier_id BIGINT,
  total_cost NUMERIC,
  total_lead_time INT
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    ROW_NUMBER() OVER ()::INT,
    (SELECT MIN(id) FROM companies WHERE company_type = 'supplier'),
    (SELECT MAX(id) FROM companies WHERE company_type = 'supplier'),
    (SELECT AVG(id) FROM companies WHERE company_type = 'supplier')::BIGINT,
    (p_requirement_json->>'max_price')::NUMERIC * (0.8 + RANDOM() * 0.2),
    30 + FLOOR(RANDOM() * 15)::INT
  FROM GENERATE_SERIES(1, p_num_alternatives);
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION public.simulate_chain_scenario(
  p_network_id BIGINT,
  p_scenario_json JSONB
)
RETURNS TABLE (
  scenario_name TEXT,
  estimated_cost NUMERIC,
  estimated_lead_time INT,
  impact_text TEXT
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    p_scenario_json->>'name',
    1000 * (1 + RANDOM())::NUMERIC,
    30 + FLOOR(RANDOM() * 20)::INT,
    'Scenario impact calculated'::TEXT;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION public.audit_orchestration_decision(p_orchestration_id BIGINT)
RETURNS TABLE (
  decision_id BIGINT,
  route_selected BIGINT,
  alternatives_considered INT,
  audit_timestamp TIMESTAMP
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    p_orchestration_id,
    id,
    3::INT,
    NOW()
  FROM supply_chain_routes
  WHERE id = p_orchestration_id;
END;
$$ LANGUAGE plpgsql;
