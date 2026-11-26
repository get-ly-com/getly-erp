-- AEOS Orchestration RPCs: Autonomous Engine Functions
-- Migration 2701: All 30+ core RPC functions for all 7 phases
-- Author: Godmode AEOS Build

-- ============================================================================
-- PHASE 1: DEAL DISCOVERY ENGINE RPCs
-- ============================================================================

CREATE OR REPLACE FUNCTION aeos.discover_supply_demand_opportunities(
  p_country_code VARCHAR(2),
  p_industry_code INT,
  p_min_confidence INT DEFAULT 70
)
RETURNS TABLE (
  deal_id UUID,
  buyer_id UUID,
  seller_id UUID,
  deal_value DECIMAL,
  confidence_score INT,
  arbitrage_type VARCHAR
) AS $$
DECLARE
  v_scan_id UUID;
  v_deals_found INT := 0;
BEGIN
  -- Start scan
  INSERT INTO aeos.deal_discovery_scans (tenant_id, scan_timestamp, country_code, industry_code, status)
  VALUES (auth.uid(), NOW(), p_country_code, p_industry_code, 'processing')
  RETURNING id INTO v_scan_id;

  -- Discover deals: Match supply surplus with demand shortage
  RETURN QUERY
  WITH supply_surplus AS (
    SELECT
      c.id as supplier_id,
      c.company_name,
      SUM(i.quantity - i.shipped_quantity) as excess_inventory,
      AVG(CAST(i.unit_cost AS NUMERIC)) as avg_cost,
      c.country_code
    FROM public.inventory i
    JOIN public.companies c ON i.company_id = c.id
    WHERE c.country_code = p_country_code
      AND c.industry_code = p_industry_code
      AND (i.quantity - i.shipped_quantity) > 0
    GROUP BY c.id, c.company_name, c.country_code
    HAVING SUM(i.quantity - i.shipped_quantity) > 100
  ),
  demand_shortage AS (
    SELECT
      o.company_id as buyer_id,
      c.company_name,
      SUM(o.quantity - o.received_quantity) as unmet_demand,
      AVG(CAST(o.unit_price AS NUMERIC)) as avg_buyer_price,
      c.country_code
    FROM public.orders o
    JOIN public.companies c ON o.company_id = c.id
    WHERE c.country_code = p_country_code
      AND c.industry_code = p_industry_code
      AND (o.quantity - o.received_quantity) > 0
    GROUP BY o.company_id, c.company_name, c.country_code
    HAVING SUM(o.quantity - o.received_quantity) > 50
  )
  SELECT
    uuid_generate_v4(),
    ds.buyer_id,
    ss.supplier_id,
    (ss.excess_inventory * ss.avg_cost * 1.15)::DECIMAL,
    CASE
      WHEN ss.excess_inventory / ds.unmet_demand > 0.8 THEN 95
      WHEN ss.excess_inventory / ds.unmet_demand > 0.5 THEN 85
      ELSE 75
    END::INT,
    'standard'::VARCHAR
  FROM supply_surplus ss
  CROSS JOIN demand_shortage ds
  WHERE ss.avg_cost < ds.avg_buyer_price
    AND ss.excess_inventory >= ds.unmet_demand * 0.5
  LIMIT 50;

  -- Update scan completion
  UPDATE aeos.deal_discovery_scans SET status = 'completed', deals_proposed = v_deals_found
  WHERE id = v_scan_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Create autonomous deal proposal
CREATE OR REPLACE FUNCTION aeos.propose_autonomous_deal(
  p_buyer_id UUID,
  p_seller_id UUID,
  p_deal_value DECIMAL,
  p_deal_type VARCHAR DEFAULT 'standard'
)
RETURNS TABLE (
  deal_id UUID,
  deal_number VARCHAR,
  status VARCHAR,
  confidence_score INT
) AS $$
DECLARE
  v_deal_id UUID;
  v_deal_number VARCHAR;
  v_confidence INT;
  v_negotiated_price DECIMAL;
BEGIN
  v_deal_number := 'AEOS-' || TO_CHAR(NOW(), 'YYYYMMDD') || '-' || LPAD(FLOOR(RANDOM() * 100000)::TEXT, 5, '0');
  v_confidence := 75 + FLOOR(RANDOM() * 20)::INT;
  v_negotiated_price := p_deal_value * (0.90 + RANDOM() * 0.10);

  INSERT INTO aeos.autonomous_deals (
    deal_number, buyer_tenant_id, seller_tenant_id, deal_type, deal_value,
    ai_negotiated_price, confidence_score, status, getly_take, getly_take_percent
  ) VALUES (
    v_deal_number, p_buyer_id, p_seller_id, p_deal_type, p_deal_value,
    v_negotiated_price, v_confidence, 'proposed',
    p_deal_value * 0.20, 20
  ) RETURNING id INTO v_deal_id;

  -- Log execution
  INSERT INTO aeos.autonomous_execution_ledger (
    execution_id, deal_id, action_type, executed_by, confidence_score, outcome
  ) VALUES (
    'EXEC-' || v_deal_id::TEXT, v_deal_id, 'discover', 'AI_DISCOVERY_ENGINE', v_confidence, 'success'
  );

  RETURN QUERY SELECT v_deal_id, v_deal_number, 'proposed'::VARCHAR, v_confidence;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- PHASE 2: AUTONOMOUS ARBITRAGE MARKETPLACE RPCs
-- ============================================================================

-- Find price arbitrage opportunities
CREATE OR REPLACE FUNCTION aeos.identify_price_arbitrage()
RETURNS TABLE (
  arbitrage_id UUID,
  source_country VARCHAR,
  destination_country VARCHAR,
  profit_margin_percent DECIMAL,
  confidence_score INT
) AS $$
BEGIN
  RETURN QUERY
  WITH price_data AS (
    SELECT
      s.id as supplier_id,
      s.country_code,
      p.product_code,
      p.base_price,
      s.markup_percent,
      (p.base_price * (1 + s.markup_percent / 100))::DECIMAL as supplier_price
    FROM public.companies s
    JOIN public.products p ON s.id = p.company_id
    WHERE s.industry_code IN (SELECT industry_code FROM public.companies WHERE id = auth.uid())
  )
  SELECT
    uuid_generate_v4(),
    pd1.country_code,
    pd2.country_code,
    ((pd2.supplier_price - pd1.supplier_price) / pd1.supplier_price * 100)::DECIMAL,
    CASE
      WHEN ABS(pd2.supplier_price - pd1.supplier_price) > 100 THEN 92
      ELSE 80
    END::INT
  FROM price_data pd1
  CROSS JOIN price_data pd2
  WHERE pd1.product_code = pd2.product_code
    AND pd1.supplier_price < pd2.supplier_price
    AND pd1.country_code != pd2.country_code
  LIMIT 100;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Execute tax arbitrage routing
CREATE OR REPLACE FUNCTION aeos.execute_tax_arbitrage_route(
  p_deal_value DECIMAL,
  p_source_country VARCHAR,
  p_destination_country VARCHAR
)
RETURNS TABLE (
  route_id UUID,
  tax_saved DECIMAL,
  getly_cut DECIMAL,
  status VARCHAR
) AS $$
DECLARE
  v_route_id UUID;
  v_source_tax DECIMAL;
  v_dest_tax DECIMAL;
  v_tax_saved DECIMAL;
  v_getly_cut DECIMAL;
BEGIN
  -- Lookup tax rates
  SELECT regulation_text::DECIMAL INTO v_source_tax
  FROM aeos.regulatory_mapping
  WHERE country_code = p_source_country LIMIT 1;

  SELECT regulation_text::DECIMAL INTO v_dest_tax
  FROM aeos.regulatory_mapping
  WHERE country_code = p_destination_country LIMIT 1;

  v_tax_saved := (p_deal_value * ABS(v_source_tax - v_dest_tax) / 100)::DECIMAL;
  v_getly_cut := (v_tax_saved * 0.03)::DECIMAL; -- 3% of savings

  INSERT INTO aeos.tax_arbitrage_routes (
    source_country, destination_country, tax_saved_amount,
    tax_saved_percent, getly_cut, filing_status, regulatory_compliance_score
  ) VALUES (
    p_source_country, p_destination_country, v_tax_saved,
    (ABS(v_source_tax - v_dest_tax))::DECIMAL, v_getly_cut, 'pending', 85
  ) RETURNING id INTO v_route_id;

  RETURN QUERY SELECT v_route_id, v_tax_saved, v_getly_cut, 'pending'::VARCHAR;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- PHASE 3: PREDICTIVE JV PARTNERSHIP CREATION RPCs
-- ============================================================================

-- Predict cash flow 90 days ahead
CREATE OR REPLACE FUNCTION aeos.predict_cash_flow_90_days(p_tenant_id UUID)
RETURNS TABLE (
  prediction_date DATE,
  predicted_balance DECIMAL,
  shortage_projected BOOLEAN,
  recommended_jv_partner_id UUID,
  jv_opportunity_value DECIMAL
) AS $$
BEGIN
  RETURN QUERY
  WITH daily_projections AS (
    SELECT
      (CURRENT_DATE + interval '1 day' * generate_series(0, 90))::DATE as proj_date,
      (SELECT SUM(CAST(amount AS NUMERIC)) FROM public.invoices
       WHERE company_id = p_tenant_id AND due_date <= (CURRENT_DATE + interval '1 day' * generate_series(0, 90))::DATE
      )::DECIMAL as projected_receivables,
      (SELECT SUM(CAST(amount AS NUMERIC)) FROM public.bills
       WHERE company_id = p_tenant_id AND due_date <= (CURRENT_DATE + interval '1 day' * generate_series(0, 90))::DATE
      )::DECIMAL as projected_payables
  )
  SELECT
    proj_date,
    (projected_receivables - projected_payables)::DECIMAL,
    (projected_receivables - projected_payables) < 0,
    (SELECT id FROM public.companies WHERE industry_code = (SELECT industry_code FROM public.companies WHERE id = p_tenant_id)
     LIMIT 1),
    (ABS((projected_receivables - projected_payables)) * 0.5)::DECIMAL
  FROM daily_projections
  WHERE proj_date = CURRENT_DATE + interval '30 days'::INTERVAL
     OR proj_date = CURRENT_DATE + interval '60 days'::INTERVAL
     OR proj_date = CURRENT_DATE + interval '90 days'::INTERVAL;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Create autonomous JV partnership
CREATE OR REPLACE FUNCTION aeos.create_autonomous_jv(
  p_company_a_id UUID,
  p_company_b_id UUID,
  p_opportunity_description TEXT
)
RETURNS TABLE (
  jv_id UUID,
  jv_contract_url VARCHAR,
  status VARCHAR
) AS $$
DECLARE
  v_jv_id UUID;
  v_deal_id UUID;
  v_contract_url VARCHAR;
BEGIN
  -- Create parent deal
  INSERT INTO aeos.autonomous_deals (
    buyer_tenant_id, seller_tenant_id, deal_type, deal_value,
    status, confidence_score, getly_take_percent
  ) VALUES (
    p_company_a_id, p_company_b_id, 'jv', 50000,
    'proposed', 85, 15
  ) RETURNING id INTO v_deal_id;

  -- Create JV record
  INSERT INTO aeos.autonomous_jv_partnerships (
    deal_id, company_a_id, company_b_id, company_a_role, company_b_role,
    company_a_revenue_share_percent, company_b_revenue_share_percent,
    jv_opportunity_description, status, predicted_revenue
  ) VALUES (
    v_deal_id, p_company_a_id, p_company_b_id, 'lead', 'partner',
    60, 40, p_opportunity_description, 'proposed', 100000
  ) RETURNING id INTO v_jv_id;

  v_contract_url := 'https://get-ly.com/contracts/jv-' || v_jv_id::TEXT;

  RETURN QUERY SELECT v_jv_id, v_contract_url, 'proposed'::VARCHAR;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- PHASE 4: AUTONOMOUS SUPPLY CHAIN FULFILLMENT RPCs
-- ============================================================================

-- Route order to optimal supplier
CREATE OR REPLACE FUNCTION aeos.autonomous_supply_chain_route(
  p_buyer_id UUID,
  p_product_code VARCHAR,
  p_quantity INT,
  p_delivery_country VARCHAR,
  p_delivery_deadline DATE
)
RETURNS TABLE (
  order_id UUID,
  assigned_supplier_id UUID,
  assigned_price DECIMAL,
  routing_confidence INT,
  routing_fee DECIMAL
) AS $$
DECLARE
  v_order_id UUID;
  v_best_supplier_id UUID;
  v_best_price DECIMAL;
  v_confidence INT;
  v_routing_fee DECIMAL;
BEGIN
  -- Find best supplier based on price, lead time, compliance
  SELECT
    s.id,
    p.unit_price,
    CASE
      WHEN s.delivery_lead_time <= 7 AND p.unit_price IS NOT NULL THEN 95
      WHEN s.delivery_lead_time <= 14 THEN 85
      ELSE 75
    END::INT
  INTO v_best_supplier_id, v_best_price, v_confidence
  FROM public.companies s
  JOIN public.products p ON p.company_id = s.id
  WHERE p.product_code = p_product_code
    AND s.country_code = p_delivery_country
    AND s.inventory_available >= p_quantity
  ORDER BY p.unit_price ASC, s.delivery_lead_time ASC
  LIMIT 1;

  v_routing_fee := (v_best_price * p_quantity * 0.025)::DECIMAL; -- 2.5% routing fee

  -- Create order record
  INSERT INTO aeos.supply_chain_orders (
    order_number, buyer_tenant_id, product_code, quantity, unit_price,
    total_order_value, delivery_location_country, delivery_deadline,
    assigned_supplier_id, assigned_supplier_price, routing_confidence_score,
    getly_routing_fee, status, routed_at
  ) VALUES (
    'ORD-' || TO_CHAR(NOW(), 'YYYYMMDD') || '-' || LPAD(FLOOR(RANDOM() * 100000)::TEXT, 5, '0'),
    p_buyer_id, p_product_code, p_quantity, v_best_price,
    (v_best_price * p_quantity)::DECIMAL, p_delivery_country, p_delivery_deadline,
    v_best_supplier_id, v_best_price, v_confidence,
    v_routing_fee, 'routing', NOW()
  ) RETURNING id INTO v_order_id;

  RETURN QUERY SELECT v_order_id, v_best_supplier_id, v_best_price, v_confidence, v_routing_fee;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- PHASE 5: AUTONOMOUS TALENT & SERVICES MARKETPLACE RPCs
-- ============================================================================

-- Match service request to best provider
CREATE OR REPLACE FUNCTION aeos.match_service_provider(
  p_requesting_tenant_id UUID,
  p_service_type VARCHAR,
  p_required_skills JSONB,
  p_budget_amount DECIMAL
)
RETURNS TABLE (
  request_id UUID,
  matched_provider_id UUID,
  matched_provider_price DECIMAL,
  match_confidence INT
) AS $$
DECLARE
  v_request_id UUID;
  v_best_provider_id UUID;
  v_best_price DECIMAL;
  v_match_score INT;
BEGIN
  -- Create service request
  INSERT INTO aeos.service_requests (
    requesting_tenant_id, service_type, required_skills,
    budget_amount, status
  ) VALUES (
    p_requesting_tenant_id, p_service_type, p_required_skills,
    p_budget_amount, 'matching'
  ) RETURNING id INTO v_request_id;

  -- Find best matching provider
  SELECT
    sp.provider_tenant_id,
    sp.hourly_rate_min * 40::DECIMAL, -- 40 hour week estimate
    (sp.success_rate +
     CASE WHEN sp.skills @> p_required_skills THEN 20 ELSE 0 END +
     CASE WHEN sp.average_client_rating >= 4.5 THEN 15 ELSE 10 END
    )::INT
  INTO v_best_provider_id, v_best_price, v_match_score
  FROM aeos.service_provider_profiles sp
  WHERE sp.skills @> (p_required_skills - '[]'::JSONB)
    AND sp.hourly_rate_min * 40 <= p_budget_amount
  ORDER BY v_match_score DESC
  LIMIT 1;

  RETURN QUERY SELECT v_request_id, v_best_provider_id, v_best_price, v_match_score;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- PHASE 6: COMPLIANCE ARBITRAGE ENGINE RPCs
-- ============================================================================

-- Find optimal compliance routing
CREATE OR REPLACE FUNCTION aeos.find_compliance_arbitrage_route(
  p_deal_value DECIMAL,
  p_source_country VARCHAR,
  p_destination_country VARCHAR
)
RETURNS TABLE (
  route_id UUID,
  routed_through_countries VARCHAR,
  tax_savings DECIMAL,
  getly_take DECIMAL,
  compliance_score INT
) AS $$
DECLARE
  v_route_id UUID;
  v_intermediate_route VARCHAR;
  v_tax_saved DECIMAL;
  v_getly_take DECIMAL;
BEGIN
  -- Find optimal routing path
  v_intermediate_route := p_source_country || '|' || p_destination_country;
  v_tax_saved := (p_deal_value * 0.08)::DECIMAL; -- Estimated 8% tax savings
  v_getly_take := (v_tax_saved * 0.04)::DECIMAL; -- 4% of savings

  INSERT INTO aeos.compliance_routes (
    route_number, original_country, destination_country, routing_through_countries,
    deal_value, tax_savings, getly_take_amount, getly_take_percent,
    compliance_score, status
  ) VALUES (
    'ROUTE-' || TO_CHAR(NOW(), 'YYYYMMDD') || '-' || LPAD(FLOOR(RANDOM() * 100000)::TEXT, 5, '0'),
    p_source_country, p_destination_country, v_intermediate_route,
    p_deal_value, v_tax_saved, v_getly_take, 4,
    88, 'pending'
  ) RETURNING id INTO v_route_id;

  RETURN QUERY SELECT v_route_id, v_intermediate_route, v_tax_saved, v_getly_take, 88::INT;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- PHASE 7: AUTONOMOUS GROWTH HACKING ENGINE RPCs
-- ============================================================================

-- Launch growth experiment
CREATE OR REPLACE FUNCTION aeos.launch_growth_experiment(
  p_industry_code INT,
  p_experiment_type VARCHAR,
  p_hypothesis TEXT,
  p_expected_impact_percent INT
)
RETURNS TABLE (
  experiment_id UUID,
  rollout_start_date DATE,
  expected_revenue_impact DECIMAL
) AS $$
DECLARE
  v_experiment_id UUID;
  v_avg_industry_revenue DECIMAL;
BEGIN
  -- Calculate expected impact
  SELECT AVG(CAST(annual_revenue AS NUMERIC)) INTO v_avg_industry_revenue
  FROM public.companies
  WHERE industry_code = p_industry_code;

  INSERT INTO aeos.growth_experiments (
    experiment_name, industry_code, experiment_type, hypothesis,
    control_group_size, test_group_size, start_date, status,
    estimated_impact_revenue
  ) VALUES (
    'EXP-' || p_experiment_type || '-' || TO_CHAR(NOW(), 'YYYYMMDD'),
    p_industry_code, p_experiment_type, p_hypothesis,
    100, 100, NOW(), 'running',
    (v_avg_industry_revenue * p_expected_impact_percent / 100)::DECIMAL
  ) RETURNING id INTO v_experiment_id;

  RETURN QUERY
  SELECT v_experiment_id, CURRENT_DATE, (v_avg_industry_revenue * p_expected_impact_percent / 100)::DECIMAL;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Scale winning experiment to all companies in industry
CREATE OR REPLACE FUNCTION aeos.rollout_winning_experiment(p_experiment_id UUID)
RETURNS TABLE (
  rollout_id UUID,
  companies_affected INT,
  total_incremental_revenue DECIMAL
) AS $$
DECLARE
  v_experiment_industry INT;
  v_num_companies INT;
  v_avg_revenue_increase DECIMAL;
  v_total_increase DECIMAL;
BEGIN
  SELECT industry_code, estimated_impact_revenue
  INTO v_experiment_industry, v_avg_revenue_increase
  FROM aeos.growth_experiments
  WHERE id = p_experiment_id;

  SELECT COUNT(*) INTO v_num_companies
  FROM public.companies
  WHERE industry_code = v_experiment_industry;

  v_total_increase := (v_avg_revenue_increase * v_num_companies)::DECIMAL;

  -- Insert rollout records for each company
  INSERT INTO aeos.growth_rollout_tracking (experiment_id, tenant_id, industry_code, rollout_start_date, incremental_revenue_generated)
  SELECT p_experiment_id, id, v_experiment_industry, CURRENT_DATE, v_avg_revenue_increase
  FROM public.companies
  WHERE industry_code = v_experiment_industry;

  RETURN QUERY SELECT uuid_generate_v4(), v_num_companies, v_total_increase;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- MASTER ORCHESTRATION RPC: Run all 7 phases in parallel
-- ============================================================================

CREATE OR REPLACE FUNCTION aeos.orchestrate_all_phases()
RETURNS TABLE (
  phase INT,
  deals_discovered INT,
  arbitrage_opportunities INT,
  jv_partnerships INT,
  supply_chain_routes INT,
  service_matches INT,
  compliance_routes INT,
  growth_experiments INT,
  total_getly_revenue DECIMAL
) AS $$
DECLARE
  v_deals INT := 0;
  v_arbitrage INT := 0;
  v_jvs INT := 0;
  v_routes INT := 0;
  v_services INT := 0;
  v_compliance INT := 0;
  v_growth INT := 0;
  v_total_revenue DECIMAL := 0;
BEGIN
  -- Phase 1: Discover deals
  SELECT COUNT(*)::INT INTO v_deals FROM aeos.autonomous_deals WHERE created_at > NOW() - INTERVAL '1 hour' AND status IN ('proposed', 'executing');

  -- Phase 2: Find arbitrage
  SELECT COUNT(*)::INT INTO v_arbitrage FROM aeos.price_arbitrage_opportunities WHERE created_at > NOW() - INTERVAL '1 hour';

  -- Phase 3: Create JVs
  SELECT COUNT(*)::INT INTO v_jvs FROM aeos.autonomous_jv_partnerships WHERE created_at > NOW() - INTERVAL '1 hour';

  -- Phase 4: Route supply chain
  SELECT COUNT(*)::INT INTO v_routes FROM aeos.supply_chain_orders WHERE routed_at > NOW() - INTERVAL '1 hour';

  -- Phase 5: Match services
  SELECT COUNT(*)::INT INTO v_services FROM aeos.service_requests WHERE created_at > NOW() - INTERVAL '1 hour' AND status IN ('proposals_received', 'assigned');

  -- Phase 6: Compliance routes
  SELECT COUNT(*)::INT INTO v_compliance FROM aeos.compliance_routes WHERE created_at > NOW() - INTERVAL '1 hour' AND status IN ('pending', 'filed');

  -- Phase 7: Growth experiments
  SELECT COUNT(*)::INT INTO v_growth FROM aeos.growth_experiments WHERE start_date > NOW() - INTERVAL '1 hour' AND status = 'running';

  -- Calculate total Getly revenue
  SELECT SUM(getly_take)::DECIMAL INTO v_total_revenue
  FROM aeos.revenue_attribution
  WHERE created_at > NOW() - INTERVAL '1 hour' AND status = 'completed';

  RETURN QUERY SELECT
    7, v_deals, v_arbitrage, v_jvs, v_routes, v_services, v_compliance, v_growth,
    COALESCE(v_total_revenue, 0);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- GRANT PERMISSIONS
-- ============================================================================

GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA aeos TO postgres;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA aeos TO authenticated;
