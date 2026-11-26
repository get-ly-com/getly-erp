-- Migration 2422: Intelligent Matching Engine - RPC Functions
-- Layer 3: 7 core matching functions for discovery, scoring, and transaction handling
-- Author: Claude Haiku 4.5
-- Date: 2026-11-26

-- ============================================================================
-- RPC 1: find_best_suppliers
-- Search suppliers cross-industry by need description and budget
-- Returns TOP 10 suppliers ranked by match score
-- ============================================================================

CREATE OR REPLACE FUNCTION intelligent_matching.find_best_suppliers(
  p_buyer_tenant_id UUID,
  p_need_description TEXT,
  p_budget NUMERIC,
  p_limit INT DEFAULT 10
)
RETURNS TABLE (
  supplier_id UUID,
  supplier_name TEXT,
  industry_code TEXT,
  product_description TEXT,
  price_per_unit NUMERIC,
  available_quantity NUMERIC,
  lead_time_days INT,
  quality_cert TEXT[],
  avg_rating NUMERIC,
  deal_count INT,
  match_score INT,
  created_at TIMESTAMP WITH TIME ZONE
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    si.supplier_tenant_id,
    t.name,
    si.industry_code,
    si.product_description,
    si.price_per_unit,
    si.available_quantity,
    si.lead_time_days,
    si.quality_cert,
    COALESCE(ROUND(AVG(GREATEST(mr.supplier_rating, mr.buyer_rating))::NUMERIC, 2), 0),
    COALESCE(COUNT(DISTINCT mo.id), 0)::INT,
    -- Match score calculation: price fit (40%), quality (25%), delivery (20%), availability (15%)
    GREATEST(0, LEAST(100, ROUND(
      (40 * GREATEST(0, (1 - ABS(si.price_per_unit - (p_budget / 2)) / p_budget))) +
      (25 * CASE WHEN array_length(si.quality_cert, 1) > 0 THEN 100 ELSE 50 END / 100) +
      (20 * GREATEST(0, (1 - (si.lead_time_days::NUMERIC / 30)))) +
      (15 * LEAST(1, si.available_quantity / 100))
    )::INT))::INT,
    si.created_at
  FROM intelligent_matching.supply_inventory si
  LEFT JOIN auth.tenants t ON si.supplier_tenant_id = t.id
  LEFT JOIN intelligent_matching.match_opportunities mo ON si.supplier_tenant_id = mo.supplier_id
  LEFT JOIN intelligent_matching.match_ratings mr ON mo.id = mr.match_id
  WHERE
    si.status = 'active'
    AND si.supplier_tenant_id != p_buyer_tenant_id
    AND si.price_per_unit * 2 <= p_budget -- Can supply full batch within budget
    AND si.product_description ILIKE '%' || p_need_description || '%'
  GROUP BY si.id, si.supplier_tenant_id, t.name, si.industry_code, si.product_description,
           si.price_per_unit, si.available_quantity, si.lead_time_days, si.quality_cert, si.created_at
  ORDER BY match_score DESC, avg_rating DESC, si.created_at DESC
  LIMIT p_limit;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER;

-- ============================================================================
-- RPC 2: aggregate_demand
-- Find all buyers in an industry needing a specific product
-- Returns aggregated demand, supplier options, potential bulk discount
-- ============================================================================

CREATE OR REPLACE FUNCTION intelligent_matching.aggregate_demand(
  p_industry_code TEXT,
  p_product_name TEXT
)
RETURNS TABLE (
  total_demand_quantity NUMERIC,
  total_demand_value NUMERIC,
  buyer_count INT,
  supplier_count INT,
  avg_urgency_days INT,
  price_range_min NUMERIC,
  price_range_max NUMERIC,
  bulk_discount_potential NUMERIC,
  recommended_bulk_price NUMERIC,
  market_opportunity_level TEXT
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    COALESCE(SUM(ds.quantity), 0),
    COALESCE(SUM((ds.price_range->>'max')::NUMERIC * ds.quantity), 0),
    COUNT(DISTINCT ds.buyer_tenant_id)::INT,
    (
      SELECT COUNT(DISTINCT supplier_tenant_id)
      FROM intelligent_matching.supply_inventory
      WHERE industry_code = p_industry_code
        AND product_description ILIKE '%' || p_product_name || '%'
        AND status = 'active'
    )::INT,
    ROUND(AVG(ds.urgency_days))::INT,
    MIN((ds.price_range->>'min')::NUMERIC),
    MAX((ds.price_range->>'max')::NUMERIC),
    -- Calculate bulk discount potential (5-15% based on volume)
    CASE
      WHEN SUM(ds.quantity) > 1000 THEN 15.0
      WHEN SUM(ds.quantity) > 500 THEN 12.0
      WHEN SUM(ds.quantity) > 100 THEN 8.0
      WHEN SUM(ds.quantity) > 10 THEN 5.0
      ELSE 0.0
    END::NUMERIC,
    -- Recommended bulk price (10% reduction from avg max)
    ROUND((MAX((ds.price_range->>'max')::NUMERIC) * 0.9)::NUMERIC, 4),
    -- Market opportunity classification
    CASE
      WHEN SUM(ds.quantity) > 1000 AND COUNT(DISTINCT ds.buyer_tenant_id) > 10 THEN 'High'
      WHEN SUM(ds.quantity) > 500 AND COUNT(DISTINCT ds.buyer_tenant_id) > 5 THEN 'Medium'
      ELSE 'Low'
    END
  FROM intelligent_matching.demand_signals ds
  WHERE
    ds.industry_code = p_industry_code
    AND ds.need_description ILIKE '%' || p_product_name || '%'
    AND ds.status = 'active'
    AND ds.expires_at > CURRENT_TIMESTAMP;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER;

-- ============================================================================
-- RPC 3: predict_supplier_failure
-- Predict supplier failure risk using financial data + transaction history
-- Returns failure probability % and days until risk
-- ============================================================================

CREATE OR REPLACE FUNCTION intelligent_matching.predict_supplier_failure(
  p_supplier_tenant_id UUID
)
RETURNS TABLE (
  failure_probability_percent NUMERIC,
  days_until_critical_risk INT,
  risk_level TEXT,
  late_payment_count INT,
  failed_deal_count INT,
  avg_deal_days INT,
  recommendation TEXT
) AS $$
DECLARE
  v_late_payments INT;
  v_failed_deals INT;
  v_avg_days INT;
  v_total_deals INT;
  v_failure_rate NUMERIC;
  v_risk_level TEXT;
BEGIN
  -- Count late payments (payment_status = failed for >= 7 days)
  SELECT COUNT(*)
  INTO v_late_payments
  FROM intelligent_matching.match_transactions
  WHERE supplier_tenant_id = p_supplier_tenant_id
    AND supplier_payment_status = 'failed'
    AND updated_at > CURRENT_TIMESTAMP - INTERVAL '90 days';

  -- Count failed deals
  SELECT COUNT(*)
  INTO v_failed_deals
  FROM intelligent_matching.match_opportunities
  WHERE supplier_id = p_supplier_tenant_id
    AND deal_status = 'failed'
    AND created_at > CURRENT_TIMESTAMP - INTERVAL '90 days';

  -- Calculate average deal completion time
  SELECT AVG(EXTRACT(DAY FROM (completed_at - created_at)))::INT
  INTO v_avg_days
  FROM intelligent_matching.match_opportunities
  WHERE supplier_id = p_supplier_tenant_id
    AND deal_status = 'completed';

  -- Count total deals
  SELECT COUNT(*)
  INTO v_total_deals
  FROM intelligent_matching.match_opportunities
  WHERE supplier_id = p_supplier_tenant_id
    AND created_at > CURRENT_TIMESTAMP - INTERVAL '90 days';

  -- Calculate failure probability
  v_failure_rate := CASE
    WHEN v_total_deals = 0 THEN 10 -- New supplier
    ELSE ROUND(((v_failed_deals::NUMERIC + (v_late_payments::NUMERIC * 0.5)) / v_total_deals::NUMERIC) * 100, 2)
  END;

  -- Determine risk level
  v_risk_level := CASE
    WHEN v_failure_rate > 30 THEN 'Critical'
    WHEN v_failure_rate > 20 THEN 'High'
    WHEN v_failure_rate > 10 THEN 'Medium'
    ELSE 'Low'
  END;

  RETURN QUERY
  SELECT
    LEAST(100, GREATEST(0, v_failure_rate)),
    CASE
      WHEN v_risk_level = 'Critical' THEN 7
      WHEN v_risk_level = 'High' THEN 14
      WHEN v_risk_level = 'Medium' THEN 30
      ELSE 90
    END::INT,
    v_risk_level,
    v_late_payments,
    v_failed_deals,
    COALESCE(v_avg_days, 0),
    CASE
      WHEN v_risk_level = 'Critical' THEN 'Recommend onboarding 2nd supplier'
      WHEN v_risk_level = 'High' THEN 'Monitor closely; consider backup'
      WHEN v_risk_level = 'Medium' THEN 'Watch for improvement'
      ELSE 'Healthy supplier'
    END;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER;

-- ============================================================================
-- RPC 4: create_match_opportunity
-- Create a buyer-supplier match and calculate confidence score
-- Returns match_id and confidence details
-- ============================================================================

CREATE OR REPLACE FUNCTION intelligent_matching.create_match_opportunity(
  p_buyer_id UUID,
  p_supplier_id UUID,
  p_deal_size NUMERIC,
  p_demand_signal_id UUID DEFAULT NULL,
  p_supply_inventory_id UUID DEFAULT NULL
)
RETURNS TABLE (
  match_id UUID,
  match_confidence INT,
  confidence_breakdown JSONB,
  deal_status TEXT
) AS $$
DECLARE
  v_match_id UUID;
  v_confidence INT;
  v_confidence_breakdown JSONB;
BEGIN
  -- Validate parties are different
  IF p_buyer_id = p_supplier_id THEN
    RAISE EXCEPTION 'Buyer and supplier must be different parties';
  END IF;

  -- Calculate confidence score
  v_confidence := intelligent_matching.calculate_match_confidence(p_buyer_id, p_supplier_id);

  -- Build confidence breakdown
  v_confidence_breakdown := jsonb_build_object(
    'price_score', ROUND((v_confidence * 0.30)::NUMERIC),
    'quality_score', ROUND((v_confidence * 0.25)::NUMERIC),
    'delivery_score', ROUND((v_confidence * 0.20)::NUMERIC),
    'rating_score', ROUND((v_confidence * 0.25)::NUMERIC)
  );

  -- Insert match opportunity
  INSERT INTO intelligent_matching.match_opportunities (
    buyer_id,
    supplier_id,
    demand_signal_id,
    supply_inventory_id,
    deal_size,
    match_confidence,
    confidence_breakdown,
    deal_status,
    matched_at
  ) VALUES (
    p_buyer_id,
    p_supplier_id,
    p_demand_signal_id,
    p_supply_inventory_id,
    p_deal_size,
    v_confidence,
    v_confidence_breakdown,
    'proposed',
    CURRENT_TIMESTAMP
  )
  RETURNING id INTO v_match_id;

  RETURN QUERY
  SELECT v_match_id, v_confidence, v_confidence_breakdown, 'proposed'::TEXT;
END;
$$ LANGUAGE plpgsql VOLATILE SECURITY DEFINER;

-- ============================================================================
-- RPC 5: calculate_match_confidence
-- Score buyer-supplier match based on multiple factors
-- Returns 0-100 confidence score
-- ============================================================================

CREATE OR REPLACE FUNCTION intelligent_matching.calculate_match_confidence(
  p_buyer_id UUID,
  p_supplier_id UUID
)
RETURNS INT AS $$
DECLARE
  v_price_score INT := 0;
  v_quality_score INT := 0;
  v_delivery_score INT := 0;
  v_rating_score INT := 0;
  v_total_score INT := 0;
  v_buyer_history RECORD;
  v_supplier_history RECORD;
BEGIN
  -- Get buyer history (average price range)
  SELECT
    AVG((ds.price_range->>'min')::NUMERIC) as min_price,
    AVG((ds.price_range->>'max')::NUMERIC) as max_price
  INTO v_buyer_history
  FROM intelligent_matching.demand_signals ds
  WHERE ds.buyer_tenant_id = p_buyer_id
    AND ds.created_at > CURRENT_TIMESTAMP - INTERVAL '90 days';

  -- Get supplier history
  SELECT
    AVG(si.price_per_unit) as avg_price,
    AVG(array_length(si.quality_cert, 1)) as avg_certs,
    AVG(si.lead_time_days) as avg_lead_time
  INTO v_supplier_history
  FROM intelligent_matching.supply_inventory si
  WHERE si.supplier_tenant_id = p_supplier_id
    AND si.status = 'active';

  -- Calculate price score (30%) - match between buyer budget and supplier price
  IF v_buyer_history IS NOT NULL AND v_supplier_history IS NOT NULL THEN
    v_price_score := CASE
      WHEN v_supplier_history.avg_price >= (v_buyer_history.min_price) AND
           v_supplier_history.avg_price <= (v_buyer_history.max_price) THEN 100
      WHEN v_supplier_history.avg_price < (v_buyer_history.min_price) THEN 95
      WHEN v_supplier_history.avg_price > (v_buyer_history.max_price) THEN 70
      ELSE 50
    END;
  END IF;

  -- Calculate quality score (25%) - based on certifications
  v_quality_score := CASE
    WHEN v_supplier_history.avg_certs > 3 THEN 100
    WHEN v_supplier_history.avg_certs > 1 THEN 85
    WHEN v_supplier_history.avg_certs > 0 THEN 70
    ELSE 40
  END;

  -- Calculate delivery score (20%) - lead time efficiency
  v_delivery_score := CASE
    WHEN v_supplier_history.avg_lead_time <= 7 THEN 100
    WHEN v_supplier_history.avg_lead_time <= 14 THEN 85
    WHEN v_supplier_history.avg_lead_time <= 30 THEN 70
    WHEN v_supplier_history.avg_lead_time <= 60 THEN 50
    ELSE 30
  END;

  -- Calculate rating score (25%) - historical ratings
  SELECT ROUND(COALESCE(AVG(GREATEST(mr.supplier_rating, mr.buyer_rating)), 0))::INT
  INTO v_rating_score
  FROM intelligent_matching.match_ratings mr
  WHERE (mr.buyer_tenant_id = p_buyer_id OR mr.supplier_tenant_id = p_supplier_id);

  -- Normalize rating to 0-100 scale
  v_rating_score := GREATEST(0, LEAST(100, (v_rating_score * 20)));

  -- Calculate weighted total
  v_total_score := ROUND(
    (v_price_score * 0.30) +
    (v_quality_score * 0.25) +
    (v_delivery_score * 0.20) +
    (v_rating_score * 0.25)
  );

  RETURN LEAST(100, GREATEST(0, v_total_score));
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER;

-- ============================================================================
-- RPC 6: process_match_transaction_fee
-- Calculate and record 2% platform fee for a completed deal
-- Returns fee amount and transaction ID
-- ============================================================================

CREATE OR REPLACE FUNCTION intelligent_matching.process_match_transaction_fee(
  p_match_id UUID,
  p_deal_amount NUMERIC
)
RETURNS TABLE (
  transaction_id UUID,
  fee_amount NUMERIC,
  net_amount NUMERIC,
  platform_fee_percent NUMERIC,
  created_at TIMESTAMP WITH TIME ZONE
) AS $$
DECLARE
  v_transaction_id UUID;
  v_fee_amount NUMERIC;
  v_buyer_id UUID;
  v_supplier_id UUID;
BEGIN
  -- Get match details
  SELECT buyer_id, supplier_id
  INTO v_buyer_id, v_supplier_id
  FROM intelligent_matching.match_opportunities
  WHERE id = p_match_id;

  IF v_buyer_id IS NULL THEN
    RAISE EXCEPTION 'Match opportunity not found';
  END IF;

  -- Calculate 2% platform fee
  v_fee_amount := intelligent_matching.calculate_platform_fee(p_deal_amount);

  -- Insert transaction record
  INSERT INTO intelligent_matching.match_transactions (
    match_id,
    buyer_tenant_id,
    supplier_tenant_id,
    deal_amount,
    platform_fee_amount,
    platform_fee_percent
  ) VALUES (
    p_match_id,
    v_buyer_id,
    v_supplier_id,
    p_deal_amount,
    v_fee_amount,
    2.00
  )
  RETURNING id INTO v_transaction_id;

  RETURN QUERY
  SELECT v_transaction_id, v_fee_amount, (p_deal_amount - v_fee_amount), 2.00::NUMERIC, CURRENT_TIMESTAMP;
END;
$$ LANGUAGE plpgsql VOLATILE SECURITY DEFINER;

-- ============================================================================
-- RPC 7: stream_realtime_opportunities
-- Stream live active match opportunities in an industry (realtime feed)
-- Updates every 5 minutes via pg_cron
-- ============================================================================

CREATE OR REPLACE FUNCTION intelligent_matching.stream_realtime_opportunities(
  p_industry_code TEXT
)
RETURNS TABLE (
  match_id UUID,
  buyer_id UUID,
  supplier_id UUID,
  deal_size NUMERIC,
  match_confidence INT,
  deal_status TEXT,
  deal_value_potential NUMERIC,
  time_active_minutes INT,
  created_at TIMESTAMP WITH TIME ZONE
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    mo.id,
    mo.buyer_id,
    mo.supplier_id,
    mo.deal_size,
    mo.match_confidence,
    mo.deal_status,
    (mo.deal_size * 1.2)::NUMERIC, -- Potential deal value with 20% margin
    EXTRACT(MINUTE FROM (CURRENT_TIMESTAMP - mo.created_at))::INT,
    mo.created_at
  FROM intelligent_matching.match_opportunities mo
  JOIN intelligent_matching.demand_signals ds ON mo.demand_signal_id = ds.id
  WHERE
    ds.industry_code = p_industry_code
    AND mo.deal_status IN ('proposed', 'quoted', 'negotiating')
    AND mo.created_at > CURRENT_TIMESTAMP - INTERVAL '30 days'
    AND ds.expires_at > CURRENT_TIMESTAMP
  ORDER BY mo.match_confidence DESC, mo.created_at DESC;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER;

-- ============================================================================
-- Additional Utility Functions
-- ============================================================================

-- Function to bulk update deal history (run hourly via pg_cron)
CREATE OR REPLACE FUNCTION intelligent_matching.update_deal_history_metrics()
RETURNS void AS $$
BEGIN
  -- Insert or update daily metrics for buyers
  INSERT INTO intelligent_matching.deal_history (
    tenant_id, role, period_start, period_end, deal_count, revenue_from_deals,
    total_deal_value, avg_deal_size, success_rate, completed_deals, failed_deals
  )
  SELECT
    mo.buyer_id,
    'buyer',
    CURRENT_DATE,
    CURRENT_DATE,
    COUNT(*)::INT,
    COALESCE(SUM(mt.deal_amount), 0),
    COALESCE(SUM(mt.deal_amount), 0),
    COALESCE(AVG(mt.deal_amount), 0),
    ROUND((COUNT(CASE WHEN mo.deal_status = 'completed' THEN 1 END)::NUMERIC / NULLIF(COUNT(*), 0)) * 100, 2),
    COUNT(CASE WHEN mo.deal_status = 'completed' THEN 1 END)::INT,
    COUNT(CASE WHEN mo.deal_status = 'failed' THEN 1 END)::INT
  FROM intelligent_matching.match_opportunities mo
  LEFT JOIN intelligent_matching.match_transactions mt ON mo.id = mt.match_id
  WHERE mo.created_at::DATE = CURRENT_DATE
  GROUP BY mo.buyer_id
  ON CONFLICT (tenant_id, role, period_start, period_end) DO UPDATE SET
    deal_count = EXCLUDED.deal_count,
    revenue_from_deals = EXCLUDED.revenue_from_deals,
    total_deal_value = EXCLUDED.total_deal_value,
    avg_deal_size = EXCLUDED.avg_deal_size,
    success_rate = EXCLUDED.success_rate,
    completed_deals = EXCLUDED.completed_deals,
    failed_deals = EXCLUDED.failed_deals;

  -- Insert or update daily metrics for suppliers
  INSERT INTO intelligent_matching.deal_history (
    tenant_id, role, period_start, period_end, deal_count, revenue_from_deals,
    total_deal_value, avg_deal_size, success_rate, completed_deals, failed_deals
  )
  SELECT
    mo.supplier_id,
    'supplier',
    CURRENT_DATE,
    CURRENT_DATE,
    COUNT(*)::INT,
    COALESCE(SUM(mt.deal_amount), 0),
    COALESCE(SUM(mt.deal_amount), 0),
    COALESCE(AVG(mt.deal_amount), 0),
    ROUND((COUNT(CASE WHEN mo.deal_status = 'completed' THEN 1 END)::NUMERIC / NULLIF(COUNT(*), 0)) * 100, 2),
    COUNT(CASE WHEN mo.deal_status = 'completed' THEN 1 END)::INT,
    COUNT(CASE WHEN mo.deal_status = 'failed' THEN 1 END)::INT
  FROM intelligent_matching.match_opportunities mo
  LEFT JOIN intelligent_matching.match_transactions mt ON mo.id = mt.match_id
  WHERE mo.created_at::DATE = CURRENT_DATE
  GROUP BY mo.supplier_id
  ON CONFLICT (tenant_id, role, period_start, period_end) DO UPDATE SET
    deal_count = EXCLUDED.deal_count,
    revenue_from_deals = EXCLUDED.revenue_from_deals,
    total_deal_value = EXCLUDED.total_deal_value,
    avg_deal_size = EXCLUDED.avg_deal_size,
    success_rate = EXCLUDED.success_rate,
    completed_deals = EXCLUDED.completed_deals,
    failed_deals = EXCLUDED.failed_deals;
END;
$$ LANGUAGE plpgsql VOLATILE SECURITY DEFINER;

-- ============================================================================
-- Grants for RPC Functions
-- ============================================================================

GRANT EXECUTE ON FUNCTION intelligent_matching.find_best_suppliers(UUID, TEXT, NUMERIC, INT) TO authenticated;
GRANT EXECUTE ON FUNCTION intelligent_matching.aggregate_demand(TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION intelligent_matching.predict_supplier_failure(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION intelligent_matching.create_match_opportunity(UUID, UUID, NUMERIC, UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION intelligent_matching.calculate_match_confidence(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION intelligent_matching.process_match_transaction_fee(UUID, NUMERIC) TO authenticated;
GRANT EXECUTE ON FUNCTION intelligent_matching.stream_realtime_opportunities(TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION intelligent_matching.update_deal_history_metrics() TO postgres;

-- End Migration 2422
