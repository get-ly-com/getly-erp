-- Migration 3207: RPC Function - Track Fund ROI

CREATE OR REPLACE FUNCTION venture_capital.track_fund_roi(p_fund_id UUID, p_period TEXT)
RETURNS TABLE(
  roi_percentage NUMERIC,
  deployed_capital NUMERIC,
  num_companies INTEGER,
  total_returns NUMERIC
)
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_fund venture_capital.venture_funds%ROWTYPE;
  v_period_data venture_capital.fund_performance_tracking%ROWTYPE;
  v_deployed NUMERIC(18, 2);
  v_returns NUMERIC(18, 2);
  v_roi NUMERIC(5, 4);
  v_company_count INTEGER;
BEGIN
  v_fund := (SELECT * FROM venture_capital.venture_funds WHERE id = p_fund_id);

  IF v_fund.id IS NULL THEN
    RAISE EXCEPTION 'Fund not found';
  END IF;

  -- Get period data
  SELECT * INTO v_period_data
  FROM venture_capital.fund_performance_tracking
  WHERE fund_id = p_fund_id AND period = p_period;

  v_deployed := COALESCE(v_period_data.deployed_in_period, 0);
  v_returns := COALESCE(v_period_data.returns_in_period, 0);

  IF v_deployed > 0 THEN
    v_roi := (v_returns / v_deployed);
  ELSE
    v_roi := 0;
  END IF;

  SELECT COUNT(*) INTO v_company_count FROM venture_capital.portfolio_companies WHERE fund_id = p_fund_id;

  RETURN QUERY SELECT v_roi, v_deployed, v_company_count, v_returns;
END;
$$;

GRANT EXECUTE ON FUNCTION venture_capital.track_fund_roi TO authenticated;
