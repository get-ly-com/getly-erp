-- RPC: calculate_dividends - Distribute profits to owners
-- Migration: 3110

CREATE OR REPLACE FUNCTION equity.calculate_dividends(
  p_company_id uuid,
  p_period text
)
RETURNS void AS $$
DECLARE
  v_total_profit numeric;
  v_stake RECORD;
BEGIN
  -- Get total profit for period (from company metrics)
  SELECT monthly_profit INTO v_total_profit
  FROM genesis.company_metrics
  WHERE company_id = p_company_id;

  IF v_total_profit IS NULL THEN
    RETURN;
  END IF;

  -- Distribute to all owners by percentage
  FOR v_stake IN SELECT * FROM equity.ownership_stakes WHERE company_id = p_company_id
  LOOP
    INSERT INTO equity.dividend_tracking (company_id, owner_id, period, dividend_amount, payment_status)
    VALUES (
      p_company_id,
      v_stake.owner_id,
      p_period,
      v_total_profit * (v_stake.percentage_owned / 100.0),
      'calculated'
    )
    ON CONFLICT (company_id, owner_id, period) DO UPDATE
    SET dividend_amount = EXCLUDED.dividend_amount;
  END LOOP;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION equity.calculate_dividends(uuid, text) TO authenticated, service_role;
