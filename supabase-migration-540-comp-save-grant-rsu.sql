-- 540: comp.save_grant failed for RSU/shares grants (NULL strike_price into NOT NULL column)
-- and gave a raw check-constraint error for an unknown kind.
CREATE OR REPLACE FUNCTION comp.save_grant(p_tenant uuid, p_employee uuid, p_kind text, p_units numeric, p_strike numeric,
  p_grant_date date, p_vesting_start date, p_cliff integer, p_months integer, p_note text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $fn$
DECLARE
  v_id UUID;
BEGIN
  PERFORM comp.require_hr(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM hr.employees WHERE id = p_employee AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Employee not found';
  END IF;
  IF p_kind IS NULL OR p_kind NOT IN ('options','rsu','shares') THEN
    RAISE EXCEPTION 'Choose options, rsu or shares';
  END IF;
  IF p_kind = 'options' AND p_strike IS NULL THEN
    RAISE EXCEPTION 'Options need a strike price';
  END IF;
  INSERT INTO comp.equity_grants (tenant_id, employee_id, kind, units, strike_price, grant_date, vesting_start,
      cliff_months, vesting_months, status, note, created_by)
    VALUES (p_tenant, p_employee, p_kind, p_units, CASE WHEN p_kind = 'options' THEN p_strike ELSE 0 END, p_grant_date,
      coalesce(p_vesting_start, p_grant_date), coalesce(p_cliff, 12), coalesce(p_months, 48), 'active',
      nullif(trim(p_note), ''), auth.uid())
    RETURNING id INTO v_id;
  RETURN v_id;
END;
$fn$;
