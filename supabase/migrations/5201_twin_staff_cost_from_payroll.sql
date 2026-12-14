-- 5201: Business Twin starting cost per new hire comes from payroll.
-- 5200 guessed it as half of monthly costs per head, which is far too low when the books
-- do not yet hold payroll costs. Now: average monthly pay (basic + regular allowances) of
-- people on payroll; the old guess stays only for companies with no payroll set up.

CREATE OR REPLACE FUNCTION analytics.twin_baseline(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  v_role text := analytics.ceo_role(p_tenant);
  m jsonb;
  v_tax numeric := 0;
  v_tax_set boolean := true;
  v_head numeric;
  v_exp numeric;
  v_pay numeric;
BEGIN
  SELECT metrics INTO m FROM intelligence.company_snapshots
   WHERE company_id = p_tenant ORDER BY snapshot_date DESC LIMIT 1;
  BEGIN
    v_tax := coalesce(accounting.tax_rate(p_tenant), 0);
  EXCEPTION WHEN others THEN
    v_tax := 0; v_tax_set := false;
  END;
  -- tax_rate may be stored as a percent (20) or a fraction (0.2)
  IF v_tax > 1 THEN v_tax := v_tax / 100; END IF;
  v_head := coalesce((m->>'headcount')::numeric, 0);
  v_exp := coalesce((m->>'expenses_30d')::numeric, 0);
  -- average monthly pay of people on payroll (basic plus regular allowances)
  SELECT round(avg(coalesce(basic_monthly,0) + coalesce(housing_allowance,0) + coalesce(transport_allowance,0) + coalesce(other_allowance,0)), 2)
    INTO v_pay FROM hr.payroll_profiles
   WHERE tenant_id = p_tenant AND coalesce(basic_monthly,0) > 0;
  RETURN jsonb_build_object(
    'role', v_role,
    'base', accounting.base_currency(p_tenant),
    'has_data', m IS NOT NULL,
    'as_of', (SELECT max(snapshot_date) FROM intelligence.company_snapshots WHERE company_id = p_tenant),
    'revenue', coalesce((m->>'revenue_30d')::numeric, 0),
    'expenses', v_exp,
    'cash', coalesce((m->>'cash_balance')::numeric, 0),
    'ar_outstanding', coalesce((m->>'ar_outstanding')::numeric, 0),
    'dso_days', coalesce((m->>'dso_days')::numeric, 0),
    'headcount', v_head,
    'tax_rate', round(v_tax, 4),
    'tax_rate_set', v_tax_set,
    'staff_cost_estimate', coalesce(v_pay, CASE WHEN v_head > 0 THEN round(v_exp / v_head * 0.5, 2) ELSE 0 END),
    'staff_cost_source', CASE WHEN v_pay IS NOT NULL THEN 'payroll' ELSE 'estimate' END);
END $$;

