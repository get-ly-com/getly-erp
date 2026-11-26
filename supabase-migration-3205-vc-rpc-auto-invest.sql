-- Migration 3205: RPC Function - Auto Invest Opportunities

CREATE OR REPLACE FUNCTION venture_capital.auto_invest_opportunities(p_fund_id UUID)
RETURNS TABLE(investment_id UUID, company_id UUID, investment_amount NUMERIC)
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_fund venture_capital.venture_funds%ROWTYPE;
  v_investment_record RECORD;
BEGIN
  v_fund := (SELECT * FROM venture_capital.venture_funds WHERE id = p_fund_id);

  IF v_fund.id IS NULL THEN
    RAISE EXCEPTION 'Fund not found';
  END IF;

  -- Auto-invest in high-scoring opportunities (score > 70)
  RETURN QUERY
  WITH high_opportunity_companies AS (
    SELECT
      is.company_id,
      is.final_score,
      v_fund.available_capital / 10 as investment_amount
    FROM venture_capital.investment_scoring is
    WHERE is.fund_id = p_fund_id
      AND is.final_score > 70
      AND is.company_id NOT IN (
        SELECT company_id FROM venture_capital.portfolio_companies
        WHERE fund_id = p_fund_id
      )
    ORDER BY is.final_score DESC
    LIMIT CASE WHEN v_fund.available_capital > 0 THEN 10 ELSE 0 END
  )
  INSERT INTO venture_capital.investment_decisions (
    fund_id, target_company_id, investment_amount, investment_status, expected_return_multiple
  )
  SELECT p_fund_id, company_id, investment_amount, 'approved', 3.0
  FROM high_opportunity_companies
  RETURNING investment_decisions.id, investment_decisions.target_company_id, investment_decisions.investment_amount;
END;
$$;

GRANT EXECUTE ON FUNCTION venture_capital.auto_invest_opportunities TO authenticated;
