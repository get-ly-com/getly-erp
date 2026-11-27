-- Layer 9: Industry Economic Zones - Zone Operation RPCs

-- Create economic zone and auto-invite top performers
CREATE OR REPLACE FUNCTION zones.create_economic_zone(
  p_industry_id UUID,
  p_zone_name TEXT
)
RETURNS TABLE(
  zone_id UUID,
  zone_name TEXT,
  initial_members INTEGER,
  status TEXT,
  created_at TIMESTAMP
) AS $$
DECLARE
  v_zone_id UUID;
  v_member_count INTEGER := 0;
BEGIN
  -- Create the zone
  INSERT INTO zones.economic_zones (
    tenant_id,
    industry_id,
    zone_name,
    zone_status
  ) VALUES (
    current_setting('app.current_tenant_id', true)::UUID,
    p_industry_id,
    p_zone_name,
    'active'
  )
  RETURNING zones.economic_zones.zone_id INTO v_zone_id;

  -- Create governance record
  INSERT INTO zones.zone_governance (
    zone_id,
    voting_method
  ) VALUES (
    v_zone_id,
    'majority'
  );

  -- Auto-invite top 100 companies by performance (simulated)
  WITH top_companies AS (
    SELECT
      c.id,
      ROW_NUMBER() OVER (ORDER BY RANDOM()) as rank
    FROM auth.companies c
    WHERE c.industry_id = p_industry_id
    LIMIT 100
  )
  INSERT INTO zones.zone_members (
    zone_id,
    company_id,
    contribution_ratio,
    benefit_ratio,
    member_status
  )
  SELECT
    v_zone_id,
    tc.id,
    1.0 / 100.0,
    1.0 / 100.0,
    'active'
  FROM top_companies tc;

  GET DIAGNOSTICS v_member_count = ROW_COUNT;

  -- Update zone member count
  UPDATE zones.economic_zones
  SET member_count = v_member_count
  WHERE zone_id = v_zone_id;

  RETURN QUERY SELECT
    v_zone_id,
    p_zone_name,
    v_member_count,
    'active'::TEXT,
    NOW()::TIMESTAMP;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Coordinate collective purchasing with volume discounts
CREATE OR REPLACE FUNCTION zones.coordinate_collective_purchasing(
  p_zone_id UUID,
  p_supplier_id UUID,
  p_items JSONB
)
RETURNS TABLE(
  negotiation_id UUID,
  collective_volume NUMERIC,
  original_unit_price NUMERIC,
  negotiated_unit_price NUMERIC,
  savings_per_member NUMERIC,
  total_savings NUMERIC,
  agreement_valid_months INTEGER
) AS $$
DECLARE
  v_negotiation_id UUID;
  v_member_count INTEGER;
  v_volume NUMERIC;
  v_original_price NUMERIC;
  v_negotiated_price NUMERIC;
  v_savings_per_member NUMERIC;
  v_total_savings NUMERIC;
BEGIN
  -- Get member count for the zone
  SELECT COUNT(*) INTO v_member_count
  FROM zones.zone_members
  WHERE zone_id = p_zone_id AND member_status = 'active';

  -- Calculate volume (simulate from items JSON)
  v_volume := (p_items->0->>'quantity')::NUMERIC * v_member_count;
  v_original_price := (p_items->0->>'unit_price')::NUMERIC;

  -- Calculate negotiated price with volume discount (10% for collective)
  v_negotiated_price := v_original_price * 0.90;

  -- Calculate savings
  v_savings_per_member := (v_original_price - v_negotiated_price) * (p_items->0->>'quantity')::NUMERIC;
  v_total_savings := v_savings_per_member * v_member_count;

  -- Create supplier negotiation record
  INSERT INTO zones.supplier_negotiations_collective (
    zone_id,
    supplier_company_id,
    negotiation_items,
    collective_volume,
    unit_price_original,
    negotiated_price,
    savings_per_member,
    total_savings,
    agreement_valid_until
  ) VALUES (
    p_zone_id,
    p_supplier_id,
    p_items,
    v_volume,
    v_original_price,
    v_negotiated_price,
    v_savings_per_member,
    v_total_savings,
    NOW() + INTERVAL '12 months'
  )
  RETURNING zones.supplier_negotiations_collective.id INTO v_negotiation_id;

  -- Create collective operation record
  INSERT INTO zones.collective_operations (
    zone_id,
    operation_type,
    operation_status,
    participants,
    result_metrics,
    operation_start_date
  ) VALUES (
    p_zone_id,
    'bulk_purchasing',
    'active',
    (
      SELECT jsonb_agg(zm.company_id)
      FROM zones.zone_members zm
      WHERE zm.zone_id = p_zone_id AND zm.member_status = 'active'
    ),
    jsonb_build_object(
      'volume', v_volume,
      'discount_percentage', 10,
      'total_savings', v_total_savings
    ),
    NOW()
  );

  RETURN QUERY SELECT
    v_negotiation_id,
    v_volume,
    v_original_price,
    v_negotiated_price,
    v_savings_per_member,
    v_total_savings,
    12::INTEGER;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Measure zone margin improvement
CREATE OR REPLACE FUNCTION zones.measure_zone_margin_improvement(
  p_zone_id UUID,
  p_period TEXT
)
RETURNS TABLE(
  member_id UUID,
  company_id UUID,
  baseline_margin NUMERIC,
  improved_margin NUMERIC,
  improvement_percentage NUMERIC,
  confirmed BOOLEAN
) AS $$
DECLARE
  v_zone RECORD;
BEGIN
  SELECT * INTO v_zone FROM zones.economic_zones WHERE zone_id = p_zone_id;

  RETURN QUERY
  SELECT
    zm.id,
    zm.company_id,
    COALESCE(mit.baseline_margin_percentage, 0.0)::NUMERIC,
    COALESCE(mit.improved_margin_percentage, 0.0)::NUMERIC,
    COALESCE(mit.improvement_percentage, 0.0)::NUMERIC,
    (mit.confirmed_by > 0)::BOOLEAN
  FROM zones.zone_members zm
  LEFT JOIN zones.margin_improvement_tracking mit ON (
    mit.zone_id = zm.zone_id AND
    mit.measurement_period = p_period
  )
  WHERE zm.zone_id = p_zone_id
  AND zm.member_status = 'active'
  ORDER BY mit.improvement_percentage DESC NULLS LAST;

  -- Create performance metrics record
  INSERT INTO zones.zone_performance_metrics (
    zone_id,
    period,
    member_count,
    total_collective_volume,
    avg_member_margin_lift,
    cost_savings_total
  )
  SELECT
    p_zone_id,
    p_period,
    COUNT(DISTINCT zm.company_id),
    COALESCE(SUM(CAST(mit.baseline_margin_percentage AS NUMERIC)), 0),
    AVG(COALESCE(mit.improvement_percentage, 0))::NUMERIC,
    (
      SELECT COALESCE(SUM(snc.total_savings), 0)
      FROM zones.supplier_negotiations_collective snc
      WHERE snc.zone_id = p_zone_id
    )
  FROM zones.zone_members zm
  LEFT JOIN zones.margin_improvement_tracking mit ON mit.zone_id = zm.zone_id
  WHERE zm.zone_id = p_zone_id
  ON CONFLICT (zone_id, period) DO UPDATE SET
    member_count = EXCLUDED.member_count,
    avg_member_margin_lift = EXCLUDED.avg_member_margin_lift;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Propose collective operation (requires member voting)
CREATE OR REPLACE FUNCTION zones.propose_zone_operation(
  p_zone_id UUID,
  p_operation_type TEXT,
  p_parameters JSONB
)
RETURNS TABLE(
  operation_id UUID,
  operation_type TEXT,
  status TEXT,
  participants_count INTEGER,
  voting_required BOOLEAN,
  created_at TIMESTAMP
) AS $$
DECLARE
  v_operation_id UUID;
  v_member_count INTEGER;
BEGIN
  -- Get member count
  SELECT COUNT(*) INTO v_member_count
  FROM zones.zone_members
  WHERE zone_id = p_zone_id AND member_status = 'active';

  -- Create collective operation
  INSERT INTO zones.collective_operations (
    zone_id,
    operation_type,
    operation_status,
    participants,
    result_metrics
  ) VALUES (
    p_zone_id,
    p_operation_type,
    'proposed',
    (
      SELECT jsonb_agg(zm.company_id)
      FROM zones.zone_members zm
      WHERE zm.zone_id = p_zone_id AND zm.member_status = 'active'
    ),
    p_parameters
  )
  RETURNING zones.collective_operations.id INTO v_operation_id;

  -- Update governance record with new decision log entry
  UPDATE zones.zone_governance
  SET decision_log = jsonb_insert(
    COALESCE(decision_log, '[]'::jsonb),
    '{-1}',
    jsonb_build_object(
      'operation_id', v_operation_id,
      'type', p_operation_type,
      'status', 'proposed',
      'timestamp', NOW()
    )
  )
  WHERE zone_id = p_zone_id;

  RETURN QUERY SELECT
    v_operation_id,
    p_operation_type,
    'proposed'::TEXT,
    v_member_count,
    true::BOOLEAN,
    NOW()::TIMESTAMP;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Grant execution permissions
GRANT EXECUTE ON FUNCTION zones.create_economic_zone TO authenticated;
GRANT EXECUTE ON FUNCTION zones.coordinate_collective_purchasing TO authenticated;
GRANT EXECUTE ON FUNCTION zones.measure_zone_margin_improvement TO authenticated;
GRANT EXECUTE ON FUNCTION zones.propose_zone_operation TO authenticated;
