-- Migration 3206: RPC Function - Reinvest Fund Profits

CREATE OR REPLACE FUNCTION venture_capital.reinvest_fund_profits(p_fund_id UUID)
RETURNS TABLE(reinvested_amount NUMERIC, new_companies_spawned INTEGER)
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_fund venture_capital.venture_funds%ROWTYPE;
  v_config venture_capital.profit_reinvestment_config%ROWTYPE;
  v_total_profits NUMERIC(18, 2);
  v_reinvest_amount NUMERIC(18, 2);
  v_spawn_count INTEGER;
  v_new_company_id UUID;
  i INTEGER;
BEGIN
  v_fund := (SELECT * FROM venture_capital.venture_funds WHERE id = p_fund_id);
  v_config := (SELECT * FROM venture_capital.profit_reinvestment_config WHERE fund_id = p_fund_id);

  IF v_fund.id IS NULL THEN
    RAISE EXCEPTION 'Fund not found';
  END IF;

  -- Calculate profits from exits
  SELECT COALESCE(SUM(profit_realized), 0) INTO v_total_profits
  FROM venture_capital.exit_events
  WHERE fund_id = p_fund_id
    AND exit_date >= CURRENT_DATE - INTERVAL '1 month';

  -- Calculate reinvestment amount
  v_reinvest_amount := v_total_profits * (v_config.reinvest_percentage / 100.0);

  -- Spawn new companies and auto-invest
  v_spawn_count := LEAST(v_config.new_spawn_rate, FLOOR(v_reinvest_amount / 100000));

  FOR i IN 1..v_spawn_count LOOP
    -- Create placeholder for new spawned company investment
    INSERT INTO venture_capital.investment_decisions (
      fund_id, target_company_id, investment_amount, expected_return_multiple
    ) VALUES (
      p_fund_id, (SELECT id FROM public.companies LIMIT 1),
      v_reinvest_amount / v_spawn_count, 2.5
    );
  END LOOP;

  -- Update fund with new capital
  UPDATE venture_capital.venture_funds
  SET available_capital = available_capital + v_reinvest_amount,
      updated_at = now()
  WHERE id = p_fund_id;

  RETURN QUERY SELECT v_reinvest_amount, v_spawn_count;
END;
$$;

GRANT EXECUTE ON FUNCTION venture_capital.reinvest_fund_profits TO authenticated;
