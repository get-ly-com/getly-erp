-- Migration 3204: RPC Function - Score Investment Opportunity

CREATE OR REPLACE FUNCTION venture_capital.score_investment_opportunity(p_company_id UUID)
RETURNS NUMERIC
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_revenue_growth NUMERIC(5, 2);
  v_profitability NUMERIC(3, 2);
  v_risk NUMERIC(3, 2);
  v_market NUMERIC(3, 2);
  v_team NUMERIC(3, 2);
  v_final_score NUMERIC(3, 2);
BEGIN
  -- Retrieve company metrics (would come from actual business data)
  SELECT COALESCE(revenue_growth_rate, 0) INTO v_revenue_growth
  FROM public.companies WHERE id = p_company_id;

  -- Calculate weighted score: revenue_growth 30%, profitability 25%, risk 20%, market 15%, team 10%
  v_profitability := 75; -- Default profitability score
  v_risk := 70; -- Default risk profile score
  v_market := 80; -- Default market potential score
  v_team := 85; -- Default team quality score

  v_final_score := ROUND(
    (COALESCE(v_revenue_growth, 0) * 0.30) +
    (v_profitability * 0.25) +
    ((100 - v_risk) * 0.20) +
    (v_market * 0.15) +
    (v_team * 0.10)
  , 2);

  RETURN LEAST(GREATEST(v_final_score, 0), 100);
END;
$$;

GRANT EXECUTE ON FUNCTION venture_capital.score_investment_opportunity TO authenticated;
