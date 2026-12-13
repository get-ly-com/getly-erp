-- 5301 Real Profit Today (wave 1, pain: "I don't know if I made money this month")
-- One plain answer from the books: profit so far this month after every cost posted (wages, rent, stock used,
-- tax expenses), against the same days last month, the biggest costs, and what has not been booked yet
-- (draft bills, captured receipts waiting, unrun payroll) so the number is honest about what it leaves out.
-- Owners and admins only, like core.business_pulse.

CREATE OR REPLACE FUNCTION accounting.real_profit_today(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  v_role text;
  v_from date := date_trunc('month', current_date)::date;
  v_last_from date := (date_trunc('month', current_date) - interval '1 month')::date;
  v_last_to date := least((date_trunc('month', current_date) - interval '1 day')::date,
                          (v_last_from + (current_date - v_from))::date);
  now_pl json;
  last_pl json;
  v_net numeric; v_last numeric; v_rev numeric; v_exp numeric;
  v_cur text := accounting.base_currency(p_tenant);
  v_drafts numeric; v_draft_n int; v_waiting int;
BEGIN
  SELECT m.role INTO v_role FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid();
  IF v_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_role NOT IN ('owner', 'admin') THEN RETURN jsonb_build_object('money_visible', false); END IF;

  now_pl := accounting.profit_and_loss(p_tenant, v_from, current_date);
  last_pl := accounting.profit_and_loss(p_tenant, v_last_from, v_last_to);
  v_rev := (now_pl->>'total_revenue')::numeric;
  v_exp := (now_pl->>'total_expenses')::numeric;
  v_net := (now_pl->>'net_income')::numeric;
  v_last := (last_pl->>'net_income')::numeric;

  SELECT coalesce(sum(base_amount), 0), count(*) INTO v_drafts, v_draft_n
  FROM accounting.bills WHERE tenant_id = p_tenant AND status = 'draft' AND bill_date BETWEEN v_from AND current_date;
  SELECT count(*) INTO v_waiting FROM accounting.bill_captures
  WHERE tenant_id = p_tenant AND status NOT IN ('created', 'rejected');

  RETURN jsonb_build_object(
    'money_visible', true,
    'currency', v_cur,
    'from', v_from, 'to', current_date,
    'revenue', v_rev, 'expenses', v_exp, 'profit', v_net,
    'margin_pct', CASE WHEN v_rev > 0 THEN round(100 * v_net / v_rev, 1) END,
    'last_profit', v_last, 'last_from', v_last_from, 'last_to', v_last_to,
    'top_costs', (SELECT coalesce(jsonb_agg(jsonb_build_object('name', x->>'name', 'amount', (x->>'amount')::numeric)
                    ORDER BY (x->>'amount')::numeric DESC), '[]')
                  FROM (SELECT x FROM json_array_elements(now_pl->'expenses') x
                        ORDER BY (x->>'amount')::numeric DESC LIMIT 3) t),
    'not_booked', jsonb_build_object('draft_bills', v_draft_n, 'draft_amount', v_drafts, 'documents_waiting', v_waiting),
    'sentence', CASE
      WHEN v_rev = 0 AND v_exp = 0 THEN 'Nothing is booked for this month yet.'
      WHEN v_net >= 0 THEN format('You have made %s profit so far this month%s.', accounting.doc_money(v_net, v_cur),
             CASE WHEN v_last IS NULL OR v_last = 0 THEN ''
                  WHEN v_net >= v_last THEN format(', %s more than by this day last month', accounting.doc_money(v_net - v_last, v_cur))
                  ELSE format(', %s less than by this day last month', accounting.doc_money(v_last - v_net, v_cur)) END)
      ELSE format('You are %s down so far this month: costs are ahead of sales.', accounting.doc_money(-v_net, v_cur))
    END
    || CASE WHEN v_draft_n > 0 THEN format(' %s draft bill%s (%s) not counted yet.', v_draft_n,
             CASE WHEN v_draft_n = 1 THEN '' ELSE 's' END, accounting.doc_money(v_drafts, v_cur)) ELSE '' END);
END $$;

REVOKE ALL ON FUNCTION accounting.real_profit_today(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.real_profit_today(uuid) TO authenticated;
