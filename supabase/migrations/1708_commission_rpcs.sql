-- Migration 1708: Commission Calculation & Revenue Recognition RPCs
-- Applied: 2026-11-27

-- Calculate commission for a deal
CREATE OR REPLACE FUNCTION revenue_intelligence.calculate_commission(
  p_tenant UUID,
  p_sales_rep_id UUID,
  p_deal_id TEXT,
  p_deal_value NUMERIC,
  p_plan_id UUID DEFAULT NULL
)
  RETURNS TABLE(
    commission_id UUID,
    commission_amount NUMERIC,
    total_commission NUMERIC,
    status TEXT
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_commission_rate NUMERIC;
  v_base_commission NUMERIC;
  v_accelerator NUMERIC := 0;
BEGIN
  -- Get commission rate from plan
  SELECT base_commission_percent INTO v_commission_rate
  FROM revenue_intelligence.commission_plans
  WHERE id = p_plan_id AND tenant_id = p_tenant
  LIMIT 1;

  v_commission_rate := COALESCE(v_commission_rate, 10);
  v_base_commission := p_deal_value * v_commission_rate / 100;

  -- Calculate accelerator if threshold met
  SELECT CASE WHEN p_deal_value > acceleration_threshold
    THEN (p_deal_value - acceleration_threshold) * accelerated_percent / 100
    ELSE 0 END
  INTO v_accelerator
  FROM revenue_intelligence.commission_plans
  WHERE id = p_plan_id;

  INSERT INTO revenue_intelligence.commissions (
    tenant_id, sales_rep_id, deal_id, deal_value,
    commission_plan_id, commission_rate, accelerator_applied, accelerator_amount
  ) VALUES (
    p_tenant, p_sales_rep_id, p_deal_id, p_deal_value,
    p_plan_id, v_commission_rate, v_accelerator > 0, COALESCE(v_accelerator, 0)
  )
  RETURNING id, commission_amount, total_commission, status;
END;
$function$;

-- Generate commission payout
CREATE OR REPLACE FUNCTION revenue_intelligence.generate_payout(
  p_tenant UUID,
  p_payout_period TEXT
)
  RETURNS TABLE(
    payout_id UUID,
    total_payout NUMERIC,
    rep_count INT,
    status TEXT
  ) LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
  INSERT INTO revenue_intelligence.commission_payouts (
    tenant_id, payout_period, total_commission,
    total_accelerators, total_clawbacks, rep_count
  )
  SELECT
    p_tenant,
    p_payout_period,
    COALESCE(SUM(commission_amount), 0),
    COALESCE(SUM(accelerator_amount), 0),
    0,
    COUNT(DISTINCT sales_rep_id)
  FROM revenue_intelligence.commissions
  WHERE tenant_id = p_tenant AND status = 'approved'
  RETURNING id, net_payout, rep_count, status;
END;
$function$;

-- Grant execution rights
GRANT EXECUTE ON FUNCTION revenue_intelligence.calculate_commission(UUID, UUID, TEXT, NUMERIC, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION revenue_intelligence.generate_payout(UUID, TEXT) TO authenticated;
