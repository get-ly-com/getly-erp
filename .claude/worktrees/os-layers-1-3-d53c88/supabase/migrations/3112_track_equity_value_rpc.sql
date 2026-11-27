-- RPC: track_equity_value - Calculate company valuation
-- Migration: 3112

CREATE OR REPLACE FUNCTION equity.track_equity_value(p_company_id uuid)
RETURNS jsonb AS $$
DECLARE
  v_metrics genesis.company_metrics%ROWTYPE;
  v_valuation numeric;
  v_all_stakes jsonb;
  v_distribution equity.equity_distribution%ROWTYPE;
BEGIN
  -- Get company metrics
  SELECT * INTO v_metrics FROM genesis.company_metrics WHERE company_id = p_company_id;
  SELECT * INTO v_distribution FROM equity.equity_distribution WHERE company_id = p_company_id;

  -- Simple valuation: ARR * 3 (SaaS multiple)
  v_valuation := COALESCE(v_metrics.monthly_revenue * 12 * 3, 0);

  -- Get all ownership stakes
  SELECT jsonb_agg(
    jsonb_build_object(
      'owner_name', owner_name,
      'percentage_owned', percentage_owned,
      'equity_value', v_valuation * (percentage_owned / 100.0),
      'stake_type', stake_type
    )
  ) INTO v_all_stakes
  FROM equity.ownership_stakes
  WHERE company_id = p_company_id;

  RETURN jsonb_build_object(
    'company_id', p_company_id,
    'estimated_valuation', v_valuation,
    'monthly_revenue', COALESCE(v_metrics.monthly_revenue, 0),
    'monthly_profit', COALESCE(v_metrics.monthly_profit, 0),
    'total_shares', COALESCE(v_distribution.total_shares, 0),
    'ownership_stakes', COALESCE(v_all_stakes, '[]'::jsonb)
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION equity.track_equity_value(uuid) TO authenticated, service_role;
