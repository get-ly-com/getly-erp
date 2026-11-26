-- 331: Public sector (pack public_sector): remaining budget on the purchase order screen before sending. Run after 193b.
-- The order form sends its lines as they are typed; for each fund and account on it this returns the budget for the
-- order's fiscal year, what other orders hold, what is spent, what is left now, this order, and what would be left after.
-- When budget control is on and the order would go over, the screen says whether it will be blocked or only recorded.

CREATE OR REPLACE FUNCTION accounting.ps_po_budget_preview(p_tenant uuid, p_date date, p_lines jsonb, p_order uuid DEFAULT NULL, p_rate numeric DEFAULT NULL)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_fy int := accounting.ps_fy(p_tenant, coalesce(p_date, current_date)); s accounting.ps_settings; rows_ jsonb;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO s FROM accounting.ps_settings WHERE tenant_id = p_tenant;
  WITH l AS (
    SELECT f.id AS fund_id, f.name AS fund, nullif(x->>'account_id', '')::uuid AS account_id,
      sum(round(coalesce(nullif(x->>'quantity', '')::numeric, 0) * coalesce(nullif(x->>'unit_price', '')::numeric, 0) * coalesce(p_rate, 1), 2)) AS amount
    FROM jsonb_array_elements(coalesce(p_lines, '[]')) x
    JOIN accounting.funds f ON f.tenant_id = p_tenant AND f.cost_center_id::text = nullif(x->>'cost_center_id', '')
    WHERE nullif(x->>'account_id', '') IS NOT NULL GROUP BY 1, 2, 3),
  c AS (
    SELECT l.*, ac.code || ' ' || ac.name AS account,
      (SELECT original + amended FROM accounting.ps_appropriations a WHERE a.tenant_id = p_tenant AND a.fiscal_year = v_fy AND a.fund_id = l.fund_id AND a.account_id = l.account_id) AS budget,
      accounting.ps_committed(p_tenant, v_fy, l.fund_id, l.account_id, p_order) AS committed,
      accounting.ps_spent(p_tenant, v_fy, l.fund_id, l.account_id) AS spent
    FROM l JOIN accounting.accounts ac ON ac.id = l.account_id AND ac.tenant_id = p_tenant)
  SELECT coalesce(jsonb_agg(jsonb_build_object('fund', fund, 'account', account, 'budget', budget, 'committed', committed, 'spent', spent,
      'available', budget - committed - spent, 'this_order', amount, 'left_after', budget - committed - spent - amount,
      'over', budget IS NOT NULL AND amount > budget - committed - spent, 'no_budget', budget IS NULL) ORDER BY fund, account), '[]')
    INTO rows_ FROM c;
  RETURN jsonb_build_object('fiscal_year', v_fy, 'control_on', coalesce(s.control_on, false), 'block_overspend', coalesce(s.block_overspend, true),
    'require_appropriation', coalesce(s.require_appropriation, true), 'lines', rows_);
END;
$$;

REVOKE ALL ON FUNCTION accounting.ps_po_budget_preview(uuid, date, jsonb, uuid, numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.ps_po_budget_preview(uuid, date, jsonb, uuid, numeric) TO authenticated;

NOTIFY pgrst, 'reload schema';
