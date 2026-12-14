-- 5342 True Margin Map (wave 5, pain: "I don't know which customers or products actually earn money")
-- Profit per customer (1108, with shared costs), per product (020) and per job (751) already exist on their own
-- screens. What was missing was profit per branch or department, and one place to see all four.
--   analytics.margin_map(p_tenant, p_from, p_to)
--     branches: income, direct costs and overheads per cost centre from the ledger, so profit is after ALL costs booked
--               to that branch; lines with no cost centre are shown as "Not assigned to a branch"
--     customers: the headline from analytics.customer_profit (top earners and loss makers)

CREATE OR REPLACE FUNCTION analytics.margin_map(p_tenant uuid, p_from date DEFAULT NULL, p_to date DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_from date := coalesce(p_from, (current_date - 365));
        v_to date := coalesce(p_to, current_date);
        v_branches jsonb; v_cust jsonb;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members t WHERE t.tenant_id = p_tenant AND t.user_id = auth.uid()
                 AND t.role IN ('owner', 'admin', 'accountant')) THEN
    RAISE EXCEPTION 'Only owners, admins and accountants can see the margin map';
  END IF;
  IF v_to < v_from THEN RAISE EXCEPTION 'The end date is before the start date'; END IF;

  WITH lines AS (
    SELECT l.cost_center_id, a.type, a.code,
           sum(CASE WHEN a.type = 'revenue' THEN l.credit - l.debit ELSE 0 END) AS income,
           sum(CASE WHEN a.type = 'expense' THEN l.debit - l.credit ELSE 0 END) AS cost
    FROM accounting.journal_lines l
    JOIN accounting.journal_entries e ON e.id = l.entry_id
    JOIN accounting.accounts a ON a.id = l.account_id
    WHERE l.tenant_id = p_tenant AND e.entry_date BETWEEN v_from AND v_to AND a.type IN ('revenue', 'expense')
    GROUP BY 1, 2, 3
  ), cc AS (
    SELECT cost_center_id,
           sum(income) AS income,
           sum(cost) FILTER (WHERE code LIKE '5%') AS direct_cost,     -- cost of sales accounts
           sum(cost) FILTER (WHERE code NOT LIKE '5%') AS overheads
    FROM lines GROUP BY 1
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'cost_center_id', cc.cost_center_id,
      'name', coalesce(c.code || ' ' || c.name, 'Not assigned to a branch'),
      'income', round(coalesce(cc.income, 0), 2),
      'direct_cost', round(coalesce(cc.direct_cost, 0), 2),
      'gross_profit', round(coalesce(cc.income, 0) - coalesce(cc.direct_cost, 0), 2),
      'overheads', round(coalesce(cc.overheads, 0), 2),
      'profit', round(coalesce(cc.income, 0) - coalesce(cc.direct_cost, 0) - coalesce(cc.overheads, 0), 2),
      'margin_pct', CASE WHEN coalesce(cc.income, 0) > 0
                         THEN round((cc.income - coalesce(cc.direct_cost, 0) - coalesce(cc.overheads, 0)) / cc.income * 100, 1) END,
      'assigned', cc.cost_center_id IS NOT NULL
    ) ORDER BY (cc.cost_center_id IS NULL), coalesce(cc.income, 0) - coalesce(cc.direct_cost, 0) - coalesce(cc.overheads, 0) DESC), '[]')
  INTO v_branches
  FROM cc LEFT JOIN accounting.cost_centers c ON c.id = cc.cost_center_id;

  BEGIN
    v_cust := analytics.customer_profit(p_tenant);
  EXCEPTION WHEN others THEN v_cust := NULL;
  END;

  RETURN jsonb_build_object(
    'from', v_from, 'to', v_to, 'currency', accounting.base_currency(p_tenant),
    'branches', v_branches,
    'branch_count', (SELECT count(*) FROM jsonb_array_elements(v_branches) x WHERE (x->>'assigned')::boolean),
    'unassigned_income', (SELECT coalesce(sum((x->>'income')::numeric), 0) FROM jsonb_array_elements(v_branches) x WHERE NOT (x->>'assigned')::boolean),
    'total_income', (SELECT coalesce(sum((x->>'income')::numeric), 0) FROM jsonb_array_elements(v_branches) x),
    'total_profit', (SELECT coalesce(sum((x->>'profit')::numeric), 0) FROM jsonb_array_elements(v_branches) x),
    'customers', CASE WHEN v_cust IS NULL THEN NULL ELSE jsonb_build_object(
      'totals', v_cust->'totals',
      'top', (SELECT coalesce(jsonb_agg(c ORDER BY (c->>'profit')::numeric DESC), '[]') FROM (
               SELECT c FROM jsonb_array_elements(v_cust->'customers') c ORDER BY (c->>'profit')::numeric DESC LIMIT 5) t),
      'losing', (SELECT coalesce(jsonb_agg(c ORDER BY (c->>'profit')::numeric), '[]') FROM (
               SELECT c FROM jsonb_array_elements(v_cust->'customers') c WHERE (c->>'profit')::numeric < 0
               ORDER BY (c->>'profit')::numeric LIMIT 5) t)) END);
END $$;

REVOKE ALL ON FUNCTION analytics.margin_map(uuid, date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION analytics.margin_map(uuid, date, date) TO authenticated;
