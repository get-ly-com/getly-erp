-- 328: Public sector (pack public_sector): statutory statements in IPSAS and GASB layouts. Run after 193b, 320.
-- Each account is placed on a statement line. A sensible line is guessed from the account type and name, and you can
-- move any account to another line. Statements for a fiscal year:
--   IPSAS 1  Statement of financial position, statement of financial performance (non-exchange and exchange revenue),
--            statement of changes in net assets
--   IPSAS 2  Cash flow statement (direct method: each cash movement classed as operating, investing or financing from
--            the other side of its entry)
--   IPSAS 24 Budget and actual comparison (original budget, final budget, actual, difference) from the appropriations
--   GASB 34  Statement of net position (net investment in capital assets, restricted, unrestricted), statement of
--            activities by fund (expenses, program revenue, net cost, general revenue), governmental funds balance sheet
-- These are prepared from your own books and mappings; they are a basis for the audited statements, not a substitute.

CREATE TABLE accounting.ps_stmt_map (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  account_id uuid NOT NULL REFERENCES accounting.accounts(id) ON DELETE CASCADE,
  line text NOT NULL CHECK (line IN ('cash', 'receivables', 'inventories', 'other_current_assets', 'ppe', 'other_noncurrent_assets',
    'payables', 'borrowings', 'other_liabilities', 'net_assets', 'tax_revenue', 'transfers_revenue', 'exchange_revenue', 'other_revenue',
    'employee_costs', 'supplies', 'depreciation', 'grants_paid', 'finance_costs', 'other_expenses')),
  PRIMARY KEY (tenant_id, account_id)
);
ALTER TABLE accounting.ps_stmt_map ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON accounting.ps_stmt_map FROM PUBLIC, anon, authenticated;
CREATE POLICY members_read ON accounting.ps_stmt_map FOR SELECT TO authenticated USING (tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = auth.uid()));

CREATE OR REPLACE FUNCTION accounting.ps_stmt_guess(p_type text, p_code text, p_name text, p_cash boolean)
 RETURNS text LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $$
  SELECT CASE
    WHEN p_cash THEN 'cash'
    WHEN p_type = 'asset' AND (p_name ~* 'receivable|debtor' OR p_code LIKE '12%') THEN 'receivables'
    WHEN p_type = 'asset' AND p_name ~* 'inventor|stock' THEN 'inventories'
    WHEN p_type = 'asset' AND p_name ~* 'property|plant|equipment|building|vehicle|infrastructure|land|road|machinery|furniture|accumulated depreciation' THEN 'ppe'
    WHEN p_type = 'asset' AND p_name ~* 'prepa|deposit paid|advance' THEN 'other_current_assets'
    WHEN p_type = 'asset' THEN 'other_noncurrent_assets'
    WHEN p_type = 'liability' AND p_name ~* 'payable|creditor|accrued' THEN 'payables'
    WHEN p_type = 'liability' AND p_name ~* 'loan|borrow|bond|debt' THEN 'borrowings'
    WHEN p_type = 'liability' THEN 'other_liabilities'
    WHEN p_type = 'equity' THEN 'net_assets'
    WHEN p_type = 'revenue' AND p_name ~* 'tax|rate|levy|duty' THEN 'tax_revenue'
    WHEN p_type = 'revenue' AND p_name ~* 'grant|donat|transfer|subsid|appropriation' THEN 'transfers_revenue'
    WHEN p_type = 'revenue' AND p_name ~* 'interest|gain|other' THEN 'other_revenue'
    WHEN p_type = 'revenue' THEN 'exchange_revenue'
    WHEN p_type = 'expense' AND p_name ~* 'salar|wage|payroll|employee|staff|pension' THEN 'employee_costs'
    WHEN p_type = 'expense' AND p_name ~* 'depreciation|amortis|amortiz|impairment' THEN 'depreciation'
    WHEN p_type = 'expense' AND p_name ~* 'grant' THEN 'grants_paid'
    WHEN p_type = 'expense' AND p_name ~* 'interest|finance|bank charge' THEN 'finance_costs'
    WHEN p_type = 'expense' AND p_name ~* 'suppl|material|repair|maintenance|utilit|fuel|purchase|cost of' THEN 'supplies'
    WHEN p_type = 'expense' THEN 'other_expenses'
    ELSE 'other_noncurrent_assets' END;
$$;

CREATE OR REPLACE FUNCTION accounting.ps_stmt_map_save(p_tenant uuid, p_rows jsonb)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  INSERT INTO accounting.ps_stmt_map (tenant_id, account_id, line)
    SELECT p_tenant, a.id, r->>'line' FROM jsonb_array_elements(coalesce(p_rows, '[]')) r JOIN accounting.accounts a ON a.id::text = r->>'account_id' AND a.tenant_id = p_tenant
    WHERE nullif(r->>'line', '') IS NOT NULL
    ON CONFLICT (tenant_id, account_id) DO UPDATE SET line = EXCLUDED.line;
  DELETE FROM accounting.ps_stmt_map m USING jsonb_array_elements(coalesce(p_rows, '[]')) r
    WHERE m.tenant_id = p_tenant AND m.account_id::text = r->>'account_id' AND nullif(r->>'line', '') IS NULL;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.ps_statements(p_tenant uuid, p_fy int)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_fy int := coalesce(p_fy, accounting.ps_fy(p_tenant, current_date)); v_start date; v_end date; res jsonb;
BEGIN
  PERFORM accounting.fund_require_read(p_tenant);
  v_start := accounting.ps_fy_start(p_tenant, v_fy); v_end := (v_start + interval '1 year')::date - 1;
  CREATE TEMP TABLE IF NOT EXISTS _ps_acc (account_id uuid, code text, name text, type text, line text, opening numeric, movement numeric, closing numeric) ON COMMIT DROP;
  DELETE FROM _ps_acc;
  INSERT INTO _ps_acc
    SELECT a.id, a.code, a.name, a.type, coalesce(m.line, accounting.ps_stmt_guess(a.type, a.code, a.name, a.is_cash)),
      coalesce(sum(l.debit - l.credit) FILTER (WHERE e.entry_date < v_start), 0),
      coalesce(sum(l.debit - l.credit) FILTER (WHERE e.entry_date BETWEEN v_start AND v_end), 0),
      coalesce(sum(l.debit - l.credit) FILTER (WHERE e.entry_date <= v_end), 0)
    FROM accounting.accounts a LEFT JOIN accounting.ps_stmt_map m ON m.account_id = a.id AND m.tenant_id = p_tenant
    LEFT JOIN accounting.journal_lines l ON l.account_id = a.id AND l.tenant_id = p_tenant
    LEFT JOIN accounting.journal_entries e ON e.id = l.entry_id
    WHERE a.tenant_id = p_tenant GROUP BY a.id, a.code, a.name, a.type, a.is_cash, m.line;

  WITH lines AS (SELECT line, sum(closing) AS closing, sum(opening) AS opening, sum(movement) AS movement FROM _ps_acc GROUP BY line),
  v AS (SELECT
      (SELECT coalesce(sum(closing), 0) FROM _ps_acc WHERE type = 'asset') AS assets,
      (SELECT coalesce(-sum(closing), 0) FROM _ps_acc WHERE type = 'liability') AS liabilities,
      (SELECT coalesce(-sum(movement), 0) FROM _ps_acc WHERE type = 'revenue') AS revenue,
      (SELECT coalesce(sum(movement), 0) FROM _ps_acc WHERE type = 'expense') AS expenses,
      (SELECT coalesce(sum(opening), 0) FROM _ps_acc WHERE type = 'asset') - (SELECT coalesce(-sum(opening), 0) FROM _ps_acc WHERE type = 'liability') AS opening_net,
      (SELECT coalesce(-sum(movement), 0) FROM _ps_acc WHERE type = 'equity') AS equity_moves),
  ln AS (SELECT coalesce(jsonb_object_agg(line, jsonb_build_object('closing', closing, 'movement', movement)), '{}') AS j FROM lines),
  -- Cash flow: every entry touching cash, classed by the largest non-cash line on the other side
  cf AS (
    SELECT e.id, sum(l.debit - l.credit) FILTER (WHERE x.line = 'cash') AS cash,
      (SELECT y.line FROM accounting.journal_lines l2 JOIN _ps_acc y ON y.account_id = l2.account_id WHERE l2.entry_id = e.id AND y.line <> 'cash'
        ORDER BY abs(l2.debit - l2.credit) DESC LIMIT 1) AS other_line
    FROM accounting.journal_entries e JOIN accounting.journal_lines l ON l.entry_id = e.id JOIN _ps_acc x ON x.account_id = l.account_id
    WHERE e.tenant_id = p_tenant AND e.entry_date BETWEEN v_start AND v_end GROUP BY e.id HAVING bool_or(x.line = 'cash')),
  cfc AS (
    SELECT CASE WHEN other_line IN ('ppe', 'other_noncurrent_assets') THEN 'investing'
                WHEN other_line IN ('borrowings', 'net_assets') THEN 'financing'
                WHEN other_line IS NULL THEN 'transfers between cash accounts'
                ELSE 'operating' END AS activity,
      CASE WHEN cash >= 0 THEN 'receipts' ELSE 'payments' END AS dir, other_line, cash FROM cf WHERE coalesce(cash, 0) <> 0)
  SELECT jsonb_build_object(
    'fiscal_year', v_fy, 'from', v_start, 'to', v_end, 'organisation', (SELECT name FROM public.tenants WHERE id = p_tenant), 'currency', accounting.base_currency(p_tenant),
    'can_edit', accounting.ps_can_edit(p_tenant),
    'lines', (SELECT j FROM ln),
    'totals', (SELECT jsonb_build_object('assets', assets, 'liabilities', liabilities, 'net_assets', assets - liabilities, 'revenue', revenue, 'expenses', expenses,
        'surplus', revenue - expenses, 'opening_net_assets', opening_net, 'other_equity_movements', equity_moves) FROM v),
    'cash_flow', coalesce((SELECT jsonb_agg(jsonb_build_object('activity', activity, 'direction', dir, 'line', coalesce(other_line, 'cash'), 'amount', s) ORDER BY activity, dir, other_line)
        FROM (SELECT activity, dir, other_line, sum(cash) s FROM cfc GROUP BY 1, 2, 3) q), '[]'),
    'cash_opening', (SELECT coalesce(sum(opening), 0) FROM _ps_acc WHERE line = 'cash'),
    'cash_closing', (SELECT coalesce(sum(closing), 0) FROM _ps_acc WHERE line = 'cash'),
    'budget_vs_actual', coalesce((SELECT jsonb_agg(jsonb_build_object('fund', f.name, 'account', ac.code || ' ' || ac.name, 'original', a.original, 'final', a.original + a.amended,
        'actual', accounting.ps_spent(p_tenant, v_fy, a.fund_id, a.account_id),
        'difference', a.original + a.amended - accounting.ps_spent(p_tenant, v_fy, a.fund_id, a.account_id)) ORDER BY f.name, ac.code)
      FROM accounting.ps_appropriations a JOIN accounting.funds f ON f.id = a.fund_id JOIN accounting.accounts ac ON ac.id = a.account_id
      WHERE a.tenant_id = p_tenant AND a.fiscal_year = v_fy), '[]'),
    -- GASB: what restricted funds hold, what capital assets are, the rest unrestricted
    'gasb', jsonb_build_object(
      'capital_assets', (SELECT coalesce(sum(closing), 0) FROM _ps_acc WHERE line = 'ppe'),
      'capital_debt', (SELECT coalesce(-sum(closing), 0) FROM _ps_acc WHERE line = 'borrowings'),
      'restricted', coalesce((SELECT sum(l.credit - l.debit) FROM accounting.journal_lines l JOIN accounting.journal_entries e ON e.id = l.entry_id
          JOIN accounting.funds f ON f.cost_center_id = l.cost_center_id AND f.kind = 'restricted' JOIN accounting.accounts a ON a.id = l.account_id
          WHERE l.tenant_id = p_tenant AND a.type IN ('revenue', 'expense') AND e.entry_date <= v_end), 0),
      'activities', coalesce((SELECT jsonb_agg(z ORDER BY z->>'function') FROM (
          SELECT jsonb_build_object('function', coalesce(f.name, cc.name, 'General government'),
            'expenses', coalesce(sum(l.debit - l.credit) FILTER (WHERE x.type = 'expense'), 0),
            'charges_for_services', coalesce(sum(l.credit - l.debit) FILTER (WHERE x.line = 'exchange_revenue'), 0),
            'grants_and_contributions', coalesce(sum(l.credit - l.debit) FILTER (WHERE x.line = 'transfers_revenue'), 0),
            'net', coalesce(sum(l.credit - l.debit) FILTER (WHERE x.line IN ('exchange_revenue', 'transfers_revenue')), 0) - coalesce(sum(l.debit - l.credit) FILTER (WHERE x.type = 'expense'), 0)) z
          FROM accounting.journal_lines l JOIN accounting.journal_entries e ON e.id = l.entry_id JOIN _ps_acc x ON x.account_id = l.account_id
          LEFT JOIN accounting.cost_centers cc ON cc.id = l.cost_center_id LEFT JOIN accounting.funds f ON f.cost_center_id = l.cost_center_id
          WHERE l.tenant_id = p_tenant AND e.entry_date BETWEEN v_start AND v_end AND x.type IN ('revenue', 'expense')
          GROUP BY coalesce(f.name, cc.name, 'General government')) q), '[]'),
      'general_revenues', (SELECT coalesce(-sum(movement), 0) FROM _ps_acc WHERE line IN ('tax_revenue', 'other_revenue')),
      'funds', coalesce((SELECT jsonb_agg(jsonb_build_object('fund', f.name, 'kind', f.kind,
          'revenues', coalesce((SELECT sum(l.credit - l.debit) FROM accounting.journal_lines l JOIN accounting.journal_entries e ON e.id = l.entry_id JOIN accounting.accounts a ON a.id = l.account_id
            WHERE l.cost_center_id = f.cost_center_id AND a.type = 'revenue' AND e.entry_date BETWEEN v_start AND v_end), 0),
          'expenditures', coalesce((SELECT sum(l.debit - l.credit) FROM accounting.journal_lines l JOIN accounting.journal_entries e ON e.id = l.entry_id JOIN accounting.accounts a ON a.id = l.account_id
            WHERE l.cost_center_id = f.cost_center_id AND a.type = 'expense' AND e.entry_date BETWEEN v_start AND v_end), 0),
          'fund_balance', coalesce((SELECT sum(l.credit - l.debit) FROM accounting.journal_lines l JOIN accounting.journal_entries e ON e.id = l.entry_id JOIN accounting.accounts a ON a.id = l.account_id
            WHERE l.cost_center_id = f.cost_center_id AND a.type IN ('revenue', 'expense') AND e.entry_date <= v_end), 0)) ORDER BY f.name)
        FROM accounting.funds f WHERE f.tenant_id = p_tenant), '[]')),
    'accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('account_id', account_id, 'code', code, 'name', name, 'type', type, 'line', line, 'closing', closing, 'movement', movement) ORDER BY code) FROM _ps_acc), '[]'))
  INTO res FROM v;
  RETURN res;
END;
$$;

REVOKE ALL ON FUNCTION accounting.ps_stmt_guess(text, text, text, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.ps_stmt_guess(text, text, text, boolean) TO authenticated;
DO $$ DECLARE f text; BEGIN
  FOREACH f IN ARRAY ARRAY['ps_stmt_map_save(uuid,jsonb)', 'ps_statements(uuid,integer)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION accounting.%s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION accounting.%s TO authenticated', f);
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
